<script lang="ts">
  import { onMount, tick, flushSync } from 'svelte';
  import { flip } from 'svelte/animate';
  import LineChart from '$lib/Components/LineChart.svelte';
  import MultiLineChart from '$lib/Components/MultiLineChart.svelte';
  import type { NormalizedSensorData, LocationData, StationHealth } from '$lib/models';
  import { getApiUrl } from '$lib/config';
  import { GUIDELINES } from '$lib/guidelines';
  import { inZoom, describeZoom } from '$lib/zoom';
  import { CHARTS, DEFAULT_ORDER, loadChartOrder, saveChartOrder, moveChart, isDefaultOrder, type ChartId } from '$lib/chartOrder';

  // ── Chart order ─────────────────────────────────────────────────────────
  // "Arrange charts" swaps the chart cards for a short list to drag (mouse,
  // or the handle on touch screens), move with the arrows, or move with the
  // arrow keys. Each browser saves its own order.
  const CHART_META = Object.fromEntries(CHARTS.map(c => [c.id, c])) as Record<ChartId, (typeof CHARTS)[number]>;
  let chartOrder: ChartId[] = [...DEFAULT_ORDER];
  let arranging = false;
  let arrangeList: HTMLElement;
  let dragId: ChartId | null = null;
  let dragGrabY = 0;   // where in the row the pointer took hold, px from its top
  let dragDy = 0;      // the dragged row's offset from its place in the list, px
  let arrangeStatus = '';  // read out by screen readers after a move

  function announce(id: ChartId) {
    arrangeStatus = `${CHART_META[id].title} moved to position ${chartOrder.indexOf(id) + 1} of ${chartOrder.length}.`;
  }

  async function moveBy(id: ChartId, delta: number, focusSelector?: string) {
    const to = chartOrder.indexOf(id) + delta;
    if (to < 0 || to >= chartOrder.length) return;
    chartOrder = moveChart(chartOrder, id, to);
    saveChartOrder(chartOrder);
    announce(id);
    // Moving a row takes the keyboard focus off it; put it back
    await tick();
    const wanted = focusSelector ? arrangeList?.querySelector<HTMLButtonElement>(focusSelector) : null;
    (wanted && !wanted.disabled ? wanted : arrangeList?.querySelector<HTMLButtonElement>(`[data-grip="${id}"]`))?.focus();
  }

  function gripKey(e: KeyboardEvent, id: ChartId) {
    const delta = { ArrowUp: -1, ArrowDown: 1, Home: -chartOrder.length, End: chartOrder.length }[e.key];
    if (delta === undefined) return;
    e.preventDefault();
    moveBy(id, Math.max(-chartOrder.indexOf(id), Math.min(chartOrder.length - 1 - chartOrder.indexOf(id), delta)));
  }

  function dragStart(e: PointerEvent, id: ChartId) {
    if (e.button !== 0 || dragId) return;
    const target = e.target as HTMLElement;
    if (target.closest('[data-move]')) return;  // the arrow buttons
    // On touch screens only the handle drags, so the rest of the row still scrolls the page
    if (e.pointerType !== 'mouse' && !target.closest('[data-grip]')) return;
    e.preventDefault();
    const row = e.currentTarget as HTMLElement;
    row.setPointerCapture(e.pointerId);
    dragGrabY = e.clientY - row.getBoundingClientRect().top;
    dragId = id;
    dragDy = 0;
  }

  function dragMove(e: PointerEvent) {
    if (!dragId) return;
    const row = e.currentTarget as HTMLElement;
    // Where the row's top would be, in the list, if it followed the pointer
    const top = e.clientY - arrangeList.getBoundingClientRect().top - dragGrabY;
    const middle = top + row.offsetHeight / 2;
    // Its place: after every other row whose middle is above the dragged row's middle
    let to = 0;
    for (const el of arrangeList.querySelectorAll<HTMLElement>('[data-row]')) {
      if (el !== row && el.offsetTop + el.offsetHeight / 2 < middle) to++;
    }
    const id = dragId;
    if (to !== chartOrder.indexOf(id)) flushSync(() => { chartOrder = moveChart(chartOrder, id, to); });
    dragDy = top - row.offsetTop;
  }

  function dragEnd() {
    if (!dragId) return;
    const id = dragId;
    dragId = null;
    dragDy = 0;
    saveChartOrder(chartOrder);
    announce(id);
  }

  function resetOrder() {
    chartOrder = [...DEFAULT_ORDER];
    saveChartOrder(chartOrder);
    arrangeStatus = 'Charts are back in the default order.';
  }

  // Define data record type that matches the LineChart component
  type DataRecord = {
    x: number;
    y: number;
  };
  
  // State variables
  let sensorData: NormalizedSensorData[] = [];
  let tempChart: DataRecord[] = [];
  let co2Chart: DataRecord[] = [];
  let humidityChart: DataRecord[] = [];
  let vocChart: DataRecord[] = [];
  let noxChart: DataRecord[] = [];
  let hchoChart: DataRecord[] = [];
  let dpChart: DataRecord[] = [];
  let loading = true;
  let error: string | null = null;

  // Location filter
  let availableLocations: LocationData[] = [];
  let selectedLocation: string | null = null;

  // Station names, stored in the database as { "1": "Living Room", ... }
  let locationNames: Record<string, string> = {};
  let editingLocation: string | null = null;
  let editingValue = '';

  function locationLabel(loc: string): string {
    return locationNames[loc]?.trim() || `Location ${loc}`;
  }

  function startEdit(loc: string) {
    editingLocation = loc;
    editingValue = locationNames[loc] ?? '';
  }

  function saveEdit() {
    if (editingLocation === null) return;
    const trimmed = editingValue.trim();
    const loc = editingLocation;
    editingLocation = null;

    if (trimmed) {
      locationNames = { ...locationNames, [loc]: trimmed };
      fetch(getApiUrl(`location-names/${loc}`), {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: trimmed })
      }).catch(err => console.error('Failed to save location name:', err));
    } else {
      const { [loc]: _, ...rest } = locationNames;
      locationNames = rest;
      fetch(getApiUrl(`location-names/${loc}`), { method: 'DELETE' })
        .catch(err => console.error('Failed to delete location name:', err));
    }
  }

  // Svelte action: focus an input as soon as it mounts.
  function focusOnMount(node: HTMLInputElement) {
    node.focus();
    node.select();
  }

  // Date range filters
  let startDate: string = '';
  let endDate: string = '';
  let startHour: number = 0;
  let endHour: number = 23;
  
  // Time formatter options for X-axis
  function getTimeFormat() {
    if (!tempChart.length) return undefined;
    
    // Calculate time span in hours
    const firstTimestamp = Math.min(...tempChart.map(d => d.x));
    const lastTimestamp = Math.max(...tempChart.map(d => d.x));
    const timeSpanHours = (lastTimestamp - firstTimestamp) / (1000 * 60 * 60);
    
    // Choose appropriate time format based on data range
    if (timeSpanHours <= 24) {
      // For 24 hours or less, show hour:minute
      return (d: any) => {
        const date = new Date(d);
        return date.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });
      };
    } else if (timeSpanHours <= 72) {
      // For 3 days or less, show day and time
      return (d: any) => {
        const date = new Date(d);
        return date.toLocaleString(undefined, { 
          weekday: 'short',
          hour: '2-digit', 
          minute: '2-digit'
        });
      };
    } else {
      // For longer periods, show month/day and hour
      return (d: any) => {
        const date = new Date(d);
        return date.toLocaleString(undefined, { 
          month: 'short', 
          day: 'numeric',
          hour: '2-digit'
        });
      };
    }
  }
  
  // Reactive axis options
  $: xAxisOptions = {
    tickFormat: getTimeFormat(),
    numTicks: 5,
    gridLine: true
  };
  
  $: tempAxisOptions = {
    minValue: tempChart.length ? Math.min(...tempChart.map(d => d.y).filter(v => !isNaN(v))) - 5 : 60,
    maxValue: tempChart.length ? Math.max(...tempChart.map(d => d.y).filter(v => !isNaN(v))) + 5 : 80,
  };
  
  $: co2AxisOptions = {
    minValue: 0,
    maxValue: co2Chart.length ? Math.max(...co2Chart.map(d => d.y).filter(v => !isNaN(v))) + 100 : 2000,
  };
  
  $: vocAxisOptions = {
    minValue: 1,
    maxValue: 500,
  };
  
  $: pmAxisOptions = {
    minValue: 0,
    maxValue: pmassChart.length ? Math.max(...pmassChart.map(d => d.y).filter(v => !isNaN(v))) * 1.2 : 50,
  };

  $: noxAxisOptions = {
    minValue: 1,
    maxValue: 500,
  };

  $: hchoAxisOptions = {
    minValue: 0,
    maxValue: hchoChart.length ? Math.max(...hchoChart.map(d => d.y).filter(v => !isNaN(v))) * 1.2 : 100,
  };

  $: dpAxisOptions = {
    minValue: dpChart.length ? Math.min(...dpChart.map(d => d.y).filter(v => !isNaN(v))) - 5 : 30,
    maxValue: dpChart.length ? Math.max(...dpChart.map(d => d.y).filter(v => !isNaN(v))) + 5 : 70,
  };
  
  // ── Time range and live refresh ────────────────────────────────────────

  // Stations report every 2 minutes, so the page refreshes on the same cycle
  const REFRESH_MS = 120000;

  // Hours back from now for a preset button ("Last 6 Hours" = 6). A preset
  // range moves forward with each refresh. null = a range picked by hand.
  let presetHours: number | null = 24;
  let lastUpdated: Date | null = null;
  let refreshFailed = false;
  let lastRefresh = 0;
  let fetchSeq = 0;

  // YYYY-MM-DD in the browser's local time (toISOString gives the UTC date,
  // which is already tomorrow in the evening in US time zones)
  function localDate(d: Date): string {
    const m = String(d.getMonth() + 1).padStart(2, '0');
    const day = String(d.getDate()).padStart(2, '0');
    return `${d.getFullYear()}-${m}-${day}`;
  }

  // Sets the range to the last `hours` hours, to the hour
  function applyPreset(hours: number) {
    const now = new Date();
    const start = new Date(now.getTime() - hours * 3600 * 1000);
    startDate = localDate(start);
    startHour = start.getHours();
    endDate = localDate(now);
    endHour = now.getHours();
  }

  function selectPreset(hours: number) {
    clearZoom();
    presetHours = hours;
    applyPreset(hours);
    fetchData();
  }

  // True while new readings can still fall inside the range
  function isLive(preset: number | null, end: string, hour: number, _updated: Date | null): boolean {
    if (preset !== null || !end) return true;
    return new Date(`${end}T${hour.toString().padStart(2, '0')}:59:59`).getTime() >= Date.now();
  }
  $: rangeLive = isLive(presetHours, endDate, endHour, lastUpdated);

  // Runs every 2 minutes, and when a hidden tab comes back into view.
  // Updates the charts in place, without the loading spinner.
  function refresh() {
    if (document.hidden) return;
    lastRefresh = Date.now();
    fetchStationHealth();
    fetchLocations();
    if (loading || !isLive(presetHours, endDate, endHour, null)) return;
    if (presetHours !== null) applyPreset(presetHours);
    fetchData(true);
  }

  // Set default date range to last 24 hours
  function setDefaultDateRange() {
    presetHours = 24;
    applyPreset(24);
  }
  
  // Format hour for display
  function formatHour(hour: number): string {
    return hour.toString().padStart(2, '0') + ':00';
  }
  
  // Get hours array for selector
  function getHours(): {value: number, label: string}[] {
    const hours = [];
    for (let i = 0; i <= 23; i++) {
      hours.push({
        value: i,
        label: formatHour(i)
      });
    }
    return hours;
  }
  
  // Hours for selection
  const hours = getHours();
  
  // Fetch available sensor locations
  async function fetchLocations() {
    try {
      const response = await fetch(getApiUrl('locations'));
      if (response.ok) {
        availableLocations = (await response.json()) ?? [];
        if (selectedLocation === null && availableLocations.length > 0) {
          selectedLocation = availableLocations[0].location;
        }
      }
    } catch (err) {
      console.error('Error fetching locations:', err);
    }
  }

  // Fetch data with the current date range and selected location.
  // quiet = a background refresh: no spinner, and the charts stay up if it fails.
  async function fetchData(quiet = false) {
    const seq = ++fetchSeq;
    if (!quiet) {
      loading = true;
      error = null;
    }
    try {
      const url = new URL(getApiUrl('sensor-data'), window.location.origin);
      if (selectedLocation !== null) url.searchParams.append('location', selectedLocation);
      if (startDate) url.searchParams.append('startDate', `${startDate}T${startHour.toString().padStart(2, '0')}:00:00`);
      if (endDate)   url.searchParams.append('endDate',   `${endDate}T${endHour.toString().padStart(2, '0')}:59:59`);
      const response = await fetch(url);
      if (!response.ok) throw new Error(`HTTP error: ${response.status}`);
      const data = (await response.json()) ?? [];
      if (seq !== fetchSeq) return;  // a newer request replaced this one
      sensorData = data;
      resolutionSec = readResolution(response);
      updateCharts();
      error = null;
      refreshFailed = false;
      lastUpdated = new Date();
    } catch (err) {
      if (seq !== fetchSeq) return;
      console.error('Error fetching data:', err);
      if (quiet && sensorData.length > 0) {
        refreshFailed = true;  // keep showing the last data; the next refresh retries
      } else {
        error = err instanceof Error ? err.message : 'Unknown error';
      }
    } finally {
      if (seq === fetchSeq) loading = false;
    }
  }

  // Handle date input changes: a range picked by hand stays where it is
  function handleDateChange() {
    clearZoom();
    presetHours = null;
    fetchData();
  }

  // Reset date filters and fetch all data
  function resetDateFilters() {
    clearZoom();
    presetHours = null;
    startDate = '';
    endDate = '';
    startHour = 0;
    endHour = 23;
    fetchData();
  }
  
  // Update all chart data
  function updateCharts() {
    const src = zoomData ?? sensorData;
    tempChart = createTimeSeriesData(src, 'temp');
    co2Chart = createTimeSeriesData(src, 'CO2');
    humidityChart = createTimeSeriesData(src, 'rH');
    vocChart = createTimeSeriesData(src, 'VOC');
    noxChart = createTimeSeriesData(src, 'NOx');
    hchoChart = createTimeSeriesData(src, 'HCHO');
    dpChart = createTimeSeriesData(src, 'indoorTd');
  }
  
  // Decimal places each measure is shown with. Values are rounded to this
  // before plotting, so the line only moves when the displayed number changes.
  const FIELD_DECIMALS: Partial<Record<keyof NormalizedSensorData, number>> = {
    pmass1: 1, pmass25: 1, pmass4: 1, pmass10: 1, HCHO: 1, absHumidity: 1
  };

  function roundTo(v: number, decimals: number): number {
    const f = 10 ** decimals;
    return Math.round(v * f) / f;
  }

  // Readings with no value for this field (null) are left out rather than
  // plotted as zero
  function createTimeSeriesData(data: NormalizedSensorData[], field: keyof NormalizedSensorData): DataRecord[] {
    const decimals = FIELD_DECIMALS[field] ?? 0;
    return data
      .filter(d => d[field] !== null && d[field] !== undefined)
      .map(d => ({
        x: new Date(d.recTime).getTime(),
        y: roundTo(Number(d[field]), decimals)
      }))
      .sort((a, b) => a.x - b.x);
  }

  // ── Zoom ───────────────────────────────────────────────────────────────

  // Time window [start, end] in ms chosen by dragging across a chart. It
  // applies to every chart, so they stay lined up. When the range on screen
  // was averaged, the window is fetched again at the finest detail the API
  // gives for it. Cleared when the station or range changes.
  // Stations report every 2 minutes: the API's finest detail
  const REPORT_SECONDS = 120;

  let zoomRange: [number, number] | null = null;
  let zoomData: NormalizedSensorData[] | null = null;
  let zoomResolution = REPORT_SECONDS;
  let zoomSeq = 0;

  function zoomTo(range: [number, number]) {
    zoomRange = range;
    if (resolutionSec > REPORT_SECONDS && selectedLocation !== null) loadZoomDetail(selectedLocation, range);
    if (overlaySeries.length > 0 && overlayResolution > REPORT_SECONDS) generateOverlay(range);
  }

  async function loadZoomDetail(loc: string, range: [number, number]) {
    const seq = ++zoomSeq;
    try {
      const { data, resolution } = await fetchRange(loc, range);
      if (seq !== zoomSeq) return;  // zoomed again, or reset, meanwhile
      zoomData = data;
      zoomResolution = resolution;
      updateCharts();
    } catch (err) {
      console.error('Error fetching zoom detail:', err);  // the averaged readings stay up
    }
  }

  // Drops the zoom and its detail; the caller fetches or redraws
  function clearZoom() {
    zoomRange = null;
    zoomData = null;
    zoomSeq++;
    if (overlayWindow) generateOverlay();
  }

  function resetZoom() {
    const hadDetail = zoomData !== null;
    clearZoom();
    if (hadDetail) updateCharts();
  }

  // ── Averaged ranges ────────────────────────────────────────────────────

  // For longer ranges the API averages readings over a longer interval than
  // REPORT_SECONDS so the whole range fits, and says how long in the
  // X-Resolution-Seconds header.
  let resolutionSec = REPORT_SECONDS;

  function readResolution(res: Response): number {
    return Number(res.headers.get('X-Resolution-Seconds')) || REPORT_SECONDS;
  }

  // "15-minute", "3-hour", "1-day"
  function resolutionLabel(sec: number): string {
    if (sec % 86400 === 0) return `${sec / 86400}-day`;
    if (sec % 3600 === 0) return `${sec / 3600}-hour`;
    return `${Math.round(sec / 60)}-minute`;
  }

  $: shownResolution = zoomRange && zoomData ? zoomResolution : resolutionSec;

  // YYYY-MM-DDTHH:MM:SS in local time, as the API takes it
  function localDateTime(ms: number): string {
    const d = new Date(ms);
    const p = (n: number) => String(n).padStart(2, '0');
    return `${localDate(d)}T${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
  }

  // One station's readings for a window, or for the selected date range
  async function fetchRange(loc: string, win: [number, number] | null = null) {
    const url = new URL(getApiUrl('sensor-data'), window.location.origin);
    url.searchParams.append('location', loc);
    if (win) {
      url.searchParams.append('startDate', localDateTime(win[0]));
      url.searchParams.append('endDate', localDateTime(win[1]));
    } else {
      if (startDate) url.searchParams.append('startDate', `${startDate}T${startHour.toString().padStart(2, '0')}:00:00`);
      if (endDate)   url.searchParams.append('endDate',   `${endDate}T${endHour.toString().padStart(2, '0')}:59:59`);
    }
    const res = await fetch(url);
    if (!res.ok) throw new Error(`HTTP ${res.status} for location ${loc}`);
    return { data: ((await res.json()) ?? []) as NormalizedSensorData[], resolution: readResolution(res) };
  }

  $: tempShown     = inZoom(tempChart, zoomRange);
  $: co2Shown      = inZoom(co2Chart, zoomRange);
  $: humidityShown = inZoom(humidityChart, zoomRange);
  $: vocShown      = inZoom(vocChart, zoomRange);
  $: pmassShown    = inZoom(pmassChart, zoomRange);

  // ── Particle size on the PM chart ──────────────────────────────────────

  type PmField = 'pmass1' | 'pmass25' | 'pmass4' | 'pmass10';
  const PM_SIZES: { field: PmField; label: string; guidelines: typeof GUIDELINES.pm25; note: string }[] = [
    { field: 'pmass1', label: 'PM1.0', guidelines: [],
      note: 'Particles up to 1 μm. There are no established guideline values for PM1.0, so no lines are drawn.' },
    { field: 'pmass25', label: 'PM2.5', guidelines: GUIDELINES.pm25,
      note: 'Warning above 15 μg/m³ (WHO guideline) and very high above 35 μg/m³ (US EPA standard), both averaged over 24 hours. Short peaks from cooking or cleaning are normal.' },
    { field: 'pmass4', label: 'PM4.0', guidelines: [],
      note: 'Particles up to 4 μm. There are no established guideline values for PM4.0, so no lines are drawn. The SEN55 calculates PM4.0 from the smaller particles it measures, so it is an estimate.' },
    { field: 'pmass10', label: 'PM10', guidelines: GUIDELINES.pm10,
      note: 'Warning above 45 μg/m³ (WHO guideline) and very high above 150 μg/m³ (US EPA standard), both averaged over 24 hours. The SEN55 calculates PM10 from the smaller particles it measures, so it is an estimate, less precise than PM2.5 (±25 μg/m³ below 100 μg/m³).' }
  ];
  let pmField: PmField = 'pmass25';
  $: pmSize = PM_SIZES.find(s => s.field === pmField) ?? PM_SIZES[1];
  $: pmassChart = createTimeSeriesData(zoomData ?? sensorData, pmField);
  // ── Absolute humidity units ────────────────────────────────────────────

  // Both are calculated from each reading's corrected temperature and
  // humidity. Unlike relative humidity, they show the amount of water in the
  // air, so they don't move when the air just warms or cools.
  type AhField = 'humidityRatio' | 'absHumidity';
  const AH_UNITS: { field: AhField; option: string; label: string; unit: string; decimals: number; note: string }[] = [
    { field: 'humidityRatio', option: 'Grains per pound', label: 'Humidity ratio', unit: 'gr/lb', decimals: 0,
      note: 'Grains of water per pound of dry air (7,000 grains to the pound), the humidity ratio on a psychrometric chart. Calculated from temperature and humidity at sea-level air pressure; it reads about 3.6% low per 1,000 ft of elevation. A 55 °F dew point is about 64 gr/lb.' },
    { field: 'absHumidity', option: 'Grams per cubic meter', label: 'Absolute humidity', unit: 'g/m³', decimals: 1,
      note: 'Grams of water vapor per cubic meter of air, calculated from temperature and humidity.' }
  ];
  let ahField: AhField = 'humidityRatio';
  $: ahUnit = AH_UNITS.find(u => u.field === ahField) ?? AH_UNITS[0];
  $: ahChart = createTimeSeriesData(zoomData ?? sensorData, ahField);
  $: ahShown = inZoom(ahChart, zoomRange);
  $: ahAxisOptions = (() => {
    const ys = ahChart.map(d => d.y).filter(v => !isNaN(v));
    if (!ys.length) return { minValue: 0, maxValue: ahField === 'humidityRatio' ? 100 : 15 };
    const pad = ahField === 'humidityRatio' ? 5 : 1;
    return { minValue: Math.max(0, Math.min(...ys) - pad), maxValue: Math.max(...ys) + pad };
  })();

  $: noxShown      = inZoom(noxChart, zoomRange);
  $: hchoShown     = inZoom(hchoChart, zoomRange);
  $: dpShown       = inZoom(dpChart, zoomRange);

  // ── Station health ─────────────────────────────────────────────────────

  let stationHealth: StationHealth[] = [];

  // A station reports every 2 minutes; 10 minutes means several missed reports
  const OFFLINE_MINUTES = 10;
  const WEAK_RSSI_DBM = -75;

  async function fetchStationHealth() {
    try {
      const response = await fetch(getApiUrl('station-health'));
      if (response.ok) stationHealth = (await response.json()) ?? [];
    } catch (err) {
      console.error('Error fetching station health:', err);
    }
  }

  type Level = 'ok' | 'warning' | 'fault' | 'unknown';
  type HealthRow = { label: string; level: Level; text: string };

  function lastSeen(m: number): string {
    if (m < 1) return 'Just now';
    if (m < 60) return `${m} min ago`;
    if (m < 48 * 60) return `${Math.round(m / 60)} h ago`;
    return `${Math.round(m / 1440)} days ago`;
  }

  function isOffline(s: StationHealth): boolean {
    return s.minutesSinceLast === null || s.minutesSinceLast > OFFLINE_MINUTES;
  }

  // One row per part of the station, each with its own status, so a weak
  // WiFi signal is never mistaken for a sensor fault. SEN55 fault flags cover
  // the last 24 hours; the other rows reflect the latest report.
  function healthRows(s: StationHealth): HealthRow[] {
    if (s.minutesSinceLast === null) {
      return [{ label: 'Reporting', level: 'unknown', text: 'No reports yet' }];
    }
    const offline = isOffline(s);
    const rows: HealthRow[] = [{
      label: 'Reporting',
      level: offline ? 'fault' : 'ok',
      text: offline ? `Offline, last report ${lastSeen(s.minutesSinceLast)}` : lastSeen(s.minutesSinceLast)
    }];

    rows.push(s.rssi === null
      ? { label: 'WiFi', level: 'unknown', text: 'No signal reading' }
      : s.rssi < WEAK_RSSI_DBM
        ? { label: 'WiFi', level: 'warning', text: `${s.rssi} dBm, weak` }
        : { label: 'WiFi', level: 'ok', text: `${s.rssi} dBm` });

    const sen55Faults: string[] = [];
    if (s.fanError) sen55Faults.push('Fan stopped');
    if (s.laserError) sen55Faults.push('PM laser fault');
    if (s.rhtError) sen55Faults.push('Temp/RH sensor fault');
    if (s.gasSensorError) sen55Faults.push('VOC/NOx sensor fault');
    rows.push(s.sen55NoData
      ? { label: 'SEN55', level: 'fault', text: 'No readings' }
      : sen55Faults.length
        ? { label: 'SEN55', level: 'fault', text: `${sen55Faults.join(', ')} (last 24 h)` }
        : s.fanSpeedWarning
          ? { label: 'SEN55', level: 'warning', text: 'Fan speed out of range (last 24 h)' }
          : { label: 'SEN55', level: 'ok', text: 'OK' });

    rows.push(s.co2NoData
      ? { label: 'CO₂ (SCD40)', level: 'fault', text: 'No readings' }
      : { label: 'CO₂ (SCD40)', level: 'ok', text: 'OK' });
    rows.push(s.hchoNoData
      ? { label: 'HCHO (SFA30)', level: 'fault', text: 'No readings' }
      : { label: 'HCHO (SFA30)', level: 'ok', text: 'OK' });

    // While a station is offline its other statuses are from its last report
    if (offline) rows.slice(1).forEach(r => (r.level = 'unknown'));
    return rows;
  }

  const LEVEL_STYLE: Record<Level, { dot: string; text: string }> = {
    ok:      { dot: 'bg-emerald-500', text: 'text-gray-600' },
    warning: { dot: 'bg-amber-400',   text: 'text-amber-700' },
    fault:   { dot: 'bg-red-500',     text: 'text-red-600' },
    unknown: { dot: 'bg-gray-300',    text: 'text-gray-400' }
  };

  // ── Overlay chart ───────────────────────────────────────────────────────

  const OVERLAY_COLORS = [
    '#ef4444', '#3b82f6', '#10b981', '#f59e0b',
    '#8b5cf6', '#f97316', '#06b6d4', '#ec4899',
    '#84cc16', '#14b8a6', '#a78bfa', '#fb923c'
  ];

  // decimals = decimal places shown in tooltips (only PM and HCHO need any)
  const OVERLAY_METRICS: { label: string; field: keyof NormalizedSensorData; decimals: number }[] = [
    { label: 'Temperature', field: 'temp',     decimals: 0 },
    { label: 'Humidity',    field: 'rH',       decimals: 0 },
    { label: 'Humidity Ratio (gr/lb)',    field: 'humidityRatio', decimals: 0 },
    { label: 'Absolute Humidity (g/m³)',  field: 'absHumidity',   decimals: 1 },
    { label: 'Dew Point',   field: 'indoorTd', decimals: 0 },
    { label: 'CO₂',         field: 'CO2',      decimals: 0 },
    { label: 'VOC Index',   field: 'VOC',      decimals: 0 },
    { label: 'PM1.0',       field: 'pmass1',   decimals: 1 },
    { label: 'PM2.5',       field: 'pmass25',  decimals: 1 },
    { label: 'PM4.0',       field: 'pmass4',   decimals: 1 },
    { label: 'PM10',        field: 'pmass10',  decimals: 1 },
    { label: 'NOx Index',   field: 'NOx',      decimals: 0 },
    { label: 'HCHO',        field: 'HCHO',     decimals: 1 },
  ];

  let overlayLocations: string[] = [];
  let overlayMetrics: (keyof NormalizedSensorData)[] = [];
  let overlayMetricsRight: (keyof NormalizedSensorData)[] = [];
  let overlaySeries: { data: { x: number; y: number }[]; color: string; label: string; axis?: 'left' | 'right'; decimals?: number }[] = [];
  let overlayLoading = false;
  let overlayError: string | null = null;

  function toggleOverlayLocation(loc: string) {
    overlayLocations = overlayLocations.includes(loc)
      ? overlayLocations.filter(l => l !== loc)
      : [...overlayLocations, loc];
  }

  function toggleOverlayMetric(field: keyof NormalizedSensorData) {
    overlayMetrics = overlayMetrics.includes(field)
      ? overlayMetrics.filter(f => f !== field)
      : [...overlayMetrics, field];
  }

  function toggleOverlayMetricRight(field: keyof NormalizedSensorData) {
    overlayMetricsRight = overlayMetricsRight.includes(field)
      ? overlayMetricsRight.filter(f => f !== field)
      : [...overlayMetricsRight, field];
  }

  function overlayLabel(loc: string, metricLabel: string): string {
    const name = locationLabel(loc);
    if (overlayLocations.length > 1 && overlayMetrics.length > 1) return `${name} · ${metricLabel}`;
    if (overlayLocations.length > 1) return name;
    return metricLabel;
  }

  // Resolution of the overlay's readings, and the zoom window they were
  // fetched for (null = the selected date range)
  let overlayResolution = REPORT_SECONDS;
  let overlayWindow: [number, number] | null = null;

  // ── Export ─────────────────────────────────────────────────────────────

  // The overlay's locations and metrics as a CSV file, for the selected date
  // range or the zoom window, as every reading or as averages (seconds)
  const EXPORT_DETAIL = [
    { seconds: 120,   label: 'Every reading' },
    { seconds: 300,   label: '5-minute averages' },
    { seconds: 900,   label: '15-minute averages' },
    { seconds: 3600,  label: 'Hourly averages' },
    { seconds: 86400, label: 'Daily averages' }
  ];
  let exportDetail = 120;

  $: exportMetricFields = [...new Set([...overlayMetrics, ...overlayMetricsRight])];
  $: exportRangeText = describeExportRange(zoomRange, startDate, startHour, endDate, endHour);

  function describeExportRange(zoom: [number, number] | null, sd: string, sh: number, ed: string, eh: number): string {
    if (zoom) return describeZoom(zoom);
    if (!sd && !ed) return 'all data';
    const p = (n: number) => n.toString().padStart(2, '0');
    const from = sd ? new Date(`${sd}T${p(sh)}:00:00`).getTime() : NaN;
    const to = ed ? new Date(`${ed}T${p(eh)}:59:59`).getTime() : Date.now();
    const dated = { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' } as const;
    return sd ? describeZoom([from, to]) : `the first reading to ${new Date(to).toLocaleString(undefined, dated)}`;
  }

  function exportCsv() {
    const url = new URL(getApiUrl('export'), window.location.origin);
    for (const loc of overlayLocations) url.searchParams.append('location', loc);
    for (const field of exportMetricFields) url.searchParams.append('metric', String(field));
    url.searchParams.append('interval', String(exportDetail));
    if (zoomRange) {
      url.searchParams.append('startDate', localDateTime(zoomRange[0]));
      url.searchParams.append('endDate', localDateTime(zoomRange[1]));
    } else {
      if (startDate) url.searchParams.append('startDate', `${startDate}T${startHour.toString().padStart(2, '0')}:00:00`);
      if (endDate)   url.searchParams.append('endDate',   `${endDate}T${endHour.toString().padStart(2, '0')}:59:59`);
    }
    // The server sends the file as a download, named for the date range
    const a = document.createElement('a');
    a.href = url.toString();
    a.download = '';
    document.body.appendChild(a);
    a.click();
    a.remove();
  }

  async function generateOverlay(win: [number, number] | null = null) {
    if (overlayLocations.length === 0 || (overlayMetrics.length === 0 && overlayMetricsRight.length === 0)) return;
    overlayLoading = true;
    overlayError = null;
    overlaySeries = [];
    overlayWindow = win;
    try {
      const results = await Promise.all(
        overlayLocations.map(async loc => ({ loc, ...(await fetchRange(loc, win)) }))
      );
      overlayResolution = Math.max(REPORT_SECONDS, ...results.map(r => r.resolution));
      let colorIdx = 0;
      const built: typeof overlaySeries = [];
      for (const { loc, data } of results) {
        for (const field of overlayMetrics) {
          const metricDef = OVERLAY_METRICS.find(m => m.field === field)!;
          built.push({
            data: createTimeSeriesData(data, field),
            color: OVERLAY_COLORS[colorIdx % OVERLAY_COLORS.length],
            label: overlayLabel(loc, metricDef.label),
            axis: 'left',
            decimals: metricDef.decimals
          });
          colorIdx++;
        }
        for (const field of overlayMetricsRight) {
          const metricDef = OVERLAY_METRICS.find(m => m.field === field)!;
          built.push({
            data: createTimeSeriesData(data, field),
            color: OVERLAY_COLORS[colorIdx % OVERLAY_COLORS.length],
            label: overlayLabel(loc, metricDef.label),
            axis: 'right',
            decimals: metricDef.decimals
          });
          colorIdx++;
        }
      }
      overlaySeries = built;
    } catch (err) {
      overlayError = err instanceof Error ? err.message : 'Unknown error';
    } finally {
      overlayLoading = false;
    }
  }

  // Initial load
  onMount(() => {
    chartOrder = loadChartOrder();
    setDefaultDateRange();
    // Names are cosmetic — load in the background, never block the page.
    fetch(getApiUrl('location-names'))
      .then(r => r.ok ? r.json() : {})
      .then(names => { locationNames = names ?? {}; })
      .catch(() => {});
    // fetchLocations must finish before fetchData so selectedLocation is set
    // to the first location.
    fetchLocations().then(() => fetchData());
    fetchStationHealth();
    lastRefresh = Date.now();

    // Live refresh. Browsers slow timers in hidden tabs, so also refresh
    // right away when the tab comes back into view after a missed cycle.
    const timer = setInterval(refresh, REFRESH_MS);
    const onVisible = () => {
      if (!document.hidden && Date.now() - lastRefresh >= REFRESH_MS) refresh();
    };
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      clearInterval(timer);
      document.removeEventListener('visibilitychange', onVisible);
    };
  });
</script>

<main class="min-h-screen bg-slate-50">

  <!-- Header -->
  <header class="bg-gradient-to-r from-slate-800 to-slate-700 shadow-lg">
    <div class="max-w-6xl mx-auto px-6 py-5 flex items-center justify-between">
      <div>
        <h1 class="text-2xl font-bold text-white tracking-tight">IAQ Dashboard</h1>
        <p class="text-slate-400 text-sm mt-0.5">Indoor Air Quality Monitoring</p>
      </div>
      {#if !loading && sensorData.length > 0}
        <div class="text-right hidden sm:block">
          <div class="text-white font-semibold">{sensorData.length.toLocaleString()} {resolutionSec > REPORT_SECONDS ? 'averages' : 'readings'}</div>
          <div class="text-slate-400 text-sm">
            {new Date(sensorData[sensorData.length - 1].recTime).toLocaleDateString()} – {new Date(sensorData[0].recTime).toLocaleDateString()}
          </div>
        </div>
      {/if}
    </div>
  </header>

  <div class="max-w-6xl mx-auto px-4 sm:px-6 py-6 space-y-4">

    <!-- Location selector -->
    {#if availableLocations.length > 0}
      <div class="bg-white rounded-xl shadow-sm border border-gray-100 p-5">
        <h2 class="text-xs font-semibold text-gray-400 uppercase tracking-wider mb-3">Sensor Location</h2>
        <div class="flex flex-wrap gap-2">
          {#each availableLocations as loc}
            {#if editingLocation === loc.location}
              <div class="flex items-center gap-1">
                <input
                  use:focusOnMount
                  bind:value={editingValue}
                  placeholder="Location {loc.location}"
                  on:keydown={e => { if (e.key === 'Enter') saveEdit(); if (e.key === 'Escape') editingLocation = null; }}
                  on:blur={saveEdit}
                  class="px-3 py-1 rounded-full text-sm border border-slate-400 focus:outline-none focus:ring-2 focus:ring-slate-500 w-36"
                />
              </div>
            {:else}
              <div class="group flex items-center gap-0.5">
                <button
                  on:click={() => { selectedLocation = loc.location; clearZoom(); fetchData(); }}
                  class="px-4 py-1.5 rounded-full text-sm font-medium transition-colors {selectedLocation === loc.location ? 'bg-slate-700 text-white' : 'bg-gray-100 text-gray-600 hover:bg-gray-200'}"
                >
                  {locationLabel(loc.location)}
                </button>
                <button
                  on:click|stopPropagation={() => startEdit(loc.location)}
                  title="Rename"
                  class="opacity-0 group-hover:opacity-100 transition-opacity p-1 rounded-full text-gray-400 hover:text-gray-600 hover:bg-gray-100"
                >
                  <svg xmlns="http://www.w3.org/2000/svg" class="w-3.5 h-3.5" viewBox="0 0 20 20" fill="currentColor">
                    <path d="M13.586 3.586a2 2 0 112.828 2.828l-.793.793-2.828-2.828.793-.793zM11.379 5.793L3 14.172V17h2.828l8.38-8.379-2.83-2.828z" />
                  </svg>
                </button>
              </div>
            {/if}
          {/each}
        </div>
      </div>
    {/if}

    <!-- Station health -->
    {#if stationHealth.length > 0}
      <div class="bg-white rounded-xl shadow-sm border border-gray-100 p-5">
        <h2 class="text-xs font-semibold text-gray-400 uppercase tracking-wider mb-3">Station Health</h2>
        <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-3">
          {#each stationHealth as s (s.location)}
            <div class="rounded-lg border border-gray-100 p-3">
              <div class="flex items-baseline justify-between gap-2">
                <span class="font-medium text-gray-700 truncate">{locationLabel(s.location)}</span>
                {#if s.firmware}<span class="text-xs text-gray-400 shrink-0">{s.firmware}</span>{/if}
              </div>
              <dl class="mt-2 space-y-1 text-xs">
                {#each healthRows(s) as row (row.label)}
                  <div class="flex items-center gap-2">
                    <span class="w-2 h-2 rounded-full shrink-0 {LEVEL_STYLE[row.level].dot}"></span>
                    <dt class="text-gray-500 w-24 shrink-0">{row.label}</dt>
                    <dd class="{LEVEL_STYLE[row.level].text} min-w-0">{row.text}</dd>
                  </div>
                {/each}
              </dl>
              {#if isOffline(s) && s.minutesSinceLast !== null}
                <p class="text-xs text-gray-400 mt-2">Sensor statuses are from the last report.</p>
              {/if}
            </div>
          {/each}
        </div>
      </div>
    {/if}

    <!-- Time range filter -->
    <div class="bg-white rounded-xl shadow-sm border border-gray-100 p-5">
      <h2 class="text-xs font-semibold text-gray-400 uppercase tracking-wider mb-4">Time Range</h2>
      <div class="grid grid-cols-1 sm:grid-cols-2 gap-6 mb-4">
        <div>
          <div class="text-sm font-medium text-gray-600 mb-2">From</div>
          <div class="flex flex-wrap gap-3">
            <div class="flex items-center gap-2">
              <label for="start-date" class="text-sm text-gray-400">Date</label>
              <input type="date" id="start-date" bind:value={startDate} on:change={handleDateChange}
                class="border border-gray-200 rounded-lg px-3 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-slate-400" />
            </div>
            <div class="flex items-center gap-2">
              <label for="start-hour" class="text-sm text-gray-400">Hour</label>
              <select id="start-hour" bind:value={startHour} on:change={handleDateChange}
                class="border border-gray-200 rounded-lg px-3 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-slate-400">
                {#each hours as hour}
                  <option value={hour.value}>{hour.label}</option>
                {/each}
              </select>
            </div>
          </div>
        </div>
        <div>
          <div class="text-sm font-medium text-gray-600 mb-2">To</div>
          <div class="flex flex-wrap gap-3">
            <div class="flex items-center gap-2">
              <label for="end-date" class="text-sm text-gray-400">Date</label>
              <input type="date" id="end-date" bind:value={endDate} on:change={handleDateChange}
                class="border border-gray-200 rounded-lg px-3 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-slate-400" />
            </div>
            <div class="flex items-center gap-2">
              <label for="end-hour" class="text-sm text-gray-400">Hour</label>
              <select id="end-hour" bind:value={endHour} on:change={handleDateChange}
                class="border border-gray-200 rounded-lg px-3 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-slate-400">
                {#each hours as hour}
                  <option value={hour.value}>{hour.label}</option>
                {/each}
              </select>
            </div>
          </div>
        </div>
      </div>
      <div class="flex flex-wrap gap-2 pt-3 border-t border-gray-100">
        <button on:click={resetDateFilters}
          class="px-3 py-1.5 rounded-lg text-sm font-medium bg-gray-100 text-gray-600 hover:bg-gray-200 transition-colors">
          Reset
        </button>
        <button on:click={() => selectPreset(30 * 24)}
          class="px-3 py-1.5 rounded-lg text-sm font-medium bg-slate-700 text-white hover:bg-slate-800 transition-colors">
          Last Month
        </button>
        <button on:click={() => selectPreset(7 * 24)}
          class="px-3 py-1.5 rounded-lg text-sm font-medium bg-slate-700 text-white hover:bg-slate-800 transition-colors">
          Last Week
        </button>
        <button on:click={() => selectPreset(24)}
          class="px-3 py-1.5 rounded-lg text-sm font-medium bg-slate-600 text-white hover:bg-slate-700 transition-colors">
          Last 24 Hours
        </button>
        <button on:click={() => selectPreset(6)}
          class="px-3 py-1.5 rounded-lg text-sm font-medium bg-slate-600 text-white hover:bg-slate-700 transition-colors">
          Last 6 Hours
        </button>
        <button on:click={() => selectPreset(1)}
          class="px-3 py-1.5 rounded-lg text-sm font-medium bg-slate-500 text-white hover:bg-slate-600 transition-colors">
          Last Hour
        </button>
      </div>
    </div>

    <!-- Loading / error / empty states -->
    {#if loading}
      <div class="flex flex-col items-center justify-center h-48 bg-white rounded-xl shadow-sm border border-gray-100">
        <div class="spinner mb-3"></div>
        <p class="text-gray-400 text-sm">Loading sensor data…</p>
      </div>
    {:else if error}
      <div class="bg-red-50 border border-red-200 text-red-700 p-5 rounded-xl">
        <p class="font-semibold mb-1">Connection error</p>
        <p class="text-sm">{error}</p>
      </div>
    {:else if sensorData.length === 0}
      <div class="bg-amber-50 border border-amber-200 text-amber-700 p-5 rounded-xl">
        <p class="font-semibold">No data</p>
        {#if availableLocations.length === 0}
          <p class="text-sm mt-1">No stations have reported yet. Stations appear here after their first report.</p>
        {:else}
          <p class="text-sm mt-1">No readings found for the selected filters.</p>
        {/if}
      </div>
    {:else}

      <!-- Summary bar -->
      <div class="text-sm text-gray-400 px-1 space-y-1">
      <p>
        Showing <span class="font-medium text-gray-600">{sensorData.length.toLocaleString()}</span> {resolutionSec > REPORT_SECONDS ? 'averages' : 'readings'}
        · <span class="font-medium text-gray-600">{new Date(sensorData[sensorData.length - 1].recTime).toLocaleString()}</span>
        → <span class="font-medium text-gray-600">{new Date(sensorData[0].recTime).toLocaleString()}</span>
        {#if lastUpdated}
          ·
          {#if refreshFailed}
            <span class="text-amber-600">Couldn't update; showing data from {lastUpdated.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}</span>
          {:else if rangeLive}
            <span>Updated {lastUpdated.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}, refreshes every 2 min</span>
          {:else}
            <span>Fixed range, not refreshing</span>
          {/if}
        {/if}
      </p>
      <div class="flex flex-wrap items-center gap-2">
        {#if zoomRange}
          <span class="text-gray-600">Zoomed to <span class="font-medium">{describeZoom(zoomRange)}</span></span>
          <button on:click={resetZoom}
            class="px-2.5 py-0.5 rounded-full text-xs font-medium bg-slate-700 text-white hover:bg-slate-800 transition-colors">
            Reset zoom
          </button>
        {:else}
          <span>Drag across a chart to zoom in on part of it.</span>
        {/if}
        {#if shownResolution > REPORT_SECONDS}
          <span class="text-gray-600" data-testid="resolution-note">Showing {resolutionLabel(shownResolution)} averages{zoomRange ? '' : ' to fit this range; zoom in to see every reading'}.</span>
        {/if}
        <button type="button" on:click={() => (arranging = !arranging)} aria-pressed={arranging}
          data-testid="arrange-toggle"
          class="ml-auto inline-flex items-center gap-1.5 px-2.5 py-0.5 rounded-full text-xs font-medium border transition-colors
            {arranging ? 'bg-slate-700 border-slate-700 text-white hover:bg-slate-800' : 'bg-white border-gray-200 text-gray-600 hover:bg-gray-50'}">
          <svg viewBox="0 0 20 20" class="w-3.5 h-3.5" fill="currentColor" aria-hidden="true">
            <path d="M6 3 2.5 7h2.75v10h1.5V7H9.5zM14 17l3.5-4h-2.75V3h-1.5v10H10.5z"/>
          </svg>
          {arranging ? 'Done arranging' : 'Arrange charts'}
        </button>
      </div>
      </div>

      <!-- Chart cards, in this browser's order -->
      {#if arranging}
        <section class="chart-card" aria-labelledby="arrange-title" data-testid="arrange-panel">
          <div class="flex flex-wrap items-start justify-between gap-3 mb-3">
            <div class="min-w-0">
              <h2 id="arrange-title" class="card-title">Arrange charts</h2>
              <p class="card-note">Drag a chart up or down, or use its arrows. The order is saved in this browser, so each device can have its own.</p>
            </div>
            <div class="flex gap-2 shrink-0">
              <button type="button" on:click={resetOrder} disabled={isDefaultOrder(chartOrder)}
                class="px-3 py-1 rounded-lg text-sm font-medium border border-gray-200 text-gray-600 hover:bg-gray-50 disabled:opacity-40 disabled:hover:bg-white transition-colors">
                Reset to default
              </button>
              <button type="button" on:click={() => (arranging = false)}
                class="px-3 py-1 rounded-lg text-sm font-medium bg-slate-700 text-white hover:bg-slate-800 transition-colors">
                Done
              </button>
            </div>
          </div>
          <ul bind:this={arrangeList} class="arrange-list" aria-label="Chart order">
            {#each chartOrder as id, i (id)}
              <li data-row={id} animate:flip={{ duration: id === dragId ? 0 : 160 }}
                class="arrange-row" class:dragging={dragId === id}
                style="border-left-color: {CHART_META[id].color};{dragId === id ? ` transform: translateY(${dragDy}px);` : ''}"
                on:pointerdown={(e) => dragStart(e, id)} on:pointermove={dragMove}
                on:pointerup={dragEnd} on:pointercancel={dragEnd}>
                <button type="button" class="grip" data-grip={id}
                  aria-label="Move {CHART_META[id].title}, position {i + 1} of {chartOrder.length}" aria-describedby="arrange-help"
                  on:keydown={(e) => gripKey(e, id)}>
                  <svg viewBox="0 0 20 20" class="w-5 h-5" fill="currentColor" aria-hidden="true">
                    <circle cx="7" cy="5" r="1.5"/><circle cx="13" cy="5" r="1.5"/>
                    <circle cx="7" cy="10" r="1.5"/><circle cx="13" cy="10" r="1.5"/>
                    <circle cx="7" cy="15" r="1.5"/><circle cx="13" cy="15" r="1.5"/>
                  </svg>
                </button>
                <span class="flex-1 min-w-0 truncate text-sm font-medium text-gray-700">{CHART_META[id].title}</span>
                <button type="button" class="move" data-move="{id}:up" disabled={i === 0}
                  aria-label="Move {CHART_META[id].title} up"
                  on:click={() => moveBy(id, -1, `[data-move="${id}:up"]`)}>
                  <svg viewBox="0 0 20 20" class="w-4 h-4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5 10 7.5l5 5"/></svg>
                </button>
                <button type="button" class="move" data-move="{id}:down" disabled={i === chartOrder.length - 1}
                  aria-label="Move {CHART_META[id].title} down"
                  on:click={() => moveBy(id, 1, `[data-move="${id}:down"]`)}>
                  <svg viewBox="0 0 20 20" class="w-4 h-4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 7.5 10 12.5l5-5"/></svg>
                </button>
              </li>
            {/each}
          </ul>
          <p id="arrange-help" class="sr-only">Use the up and down arrow keys to move it.</p>
          <p class="sr-only" aria-live="polite">{arrangeStatus}</p>
        </section>
      {:else}
      <div class="space-y-4">
        {#each chartOrder as id (id)}
          {#if id === 'temp'}
            <section class="chart-card" style="border-left-color: #ef4444">
              <div class="card-header">
                <h2 class="card-title">Temperature</h2>
              </div>
              <LineChart data={tempShown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="Temperature (°F)" color="#ef4444"
                yAxisOptions={tempAxisOptions} xAxisOptions={xAxisOptions} />
            </section>
          {:else if id === 'rh'}
            <section class="chart-card" style="border-left-color: #3b82f6">
              <div class="card-header">
                <h2 class="card-title">Humidity</h2>
              </div>
              <LineChart data={humidityShown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="Humidity (%)" color="#3b82f6"
                xAxisOptions={xAxisOptions} />
            </section>
          {:else if id === 'ah'}
            <section class="chart-card" style="border-left-color: #0ea5e9">
              <div class="card-header">
                <div class="flex items-center justify-between gap-3">
                  <h2 class="card-title">Absolute Humidity ({ahUnit.unit})</h2>
                  <label class="flex items-center gap-2 text-sm text-gray-400">
                    Units
                    <select bind:value={ahField}
                      class="border border-gray-200 rounded-lg px-2 py-1 text-sm text-gray-700 focus:outline-none focus:ring-2 focus:ring-slate-400">
                      {#each AH_UNITS as u}
                        <option value={u.field}>{u.option}</option>
                      {/each}
                    </select>
                  </label>
                </div>
                <p class="card-note">{ahUnit.note}</p>
              </div>
              <LineChart data={ahShown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="{ahUnit.label} ({ahUnit.unit})" color="#0ea5e9"
                unit={ahUnit.unit} decimals={ahUnit.decimals}
                yAxisOptions={ahAxisOptions} xAxisOptions={xAxisOptions} />
            </section>
          {:else if id === 'dp'}
            <section class="chart-card" style="border-left-color: #64748b">
              <div class="card-header">
                <h2 class="card-title">Dew Point</h2>
              </div>
              <LineChart data={dpShown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="Dew Point (°F)" color="#64748b"
                yAxisOptions={dpAxisOptions} xAxisOptions={xAxisOptions} />
            </section>
          {:else if id === 'co2'}
            <section class="chart-card" style="border-left-color: #10b981">
              <div class="card-header">
                <h2 class="card-title">CO₂</h2>
                <p class="card-note">Warning from 1,000 ppm, when ventilation should be increased; very high above 2,000 ppm (German Environment Agency indoor guide values). Health Canada's limit for homes is also 1,000 ppm, averaged over 24 hours.</p>
              </div>
              <LineChart data={co2Shown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="CO2 (ppm)" color="#10b981"
                thresholds={GUIDELINES.co2} unit="ppm"
                yAxisOptions={co2AxisOptions} xAxisOptions={xAxisOptions} />
            </section>
          {:else if id === 'voc'}
            <section class="chart-card" style="border-left-color: #8b5cf6">
              <div class="card-header">
                <h2 class="card-title">VOC</h2>
                <p class="card-note">Volatile Organic Compound index (1–500). Relative to the sensor's 24-hour rolling baseline — a value of 100 represents the average VOC level. Values above 100 indicate more VOCs than the recent average (e.g., cooking, cleaning); values below 100 indicate fewer VOCs (e.g., fresh air from an open window or air purifier).</p>
              </div>
              <LineChart data={vocShown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="VOC Index" color="#8b5cf6"
                yAxisOptions={vocAxisOptions} xAxisOptions={xAxisOptions} />
            </section>
          {:else if id === 'pm'}
            <section class="chart-card" style="border-left-color: #f59e0b">
              <div class="card-header">
                <div class="flex items-center justify-between gap-3">
                  <h2 class="card-title">Particulate Matter ({pmSize.label})</h2>
                  <label class="flex items-center gap-2 text-sm text-gray-400">
                    Particle size
                    <select bind:value={pmField}
                      class="border border-gray-200 rounded-lg px-2 py-1 text-sm text-gray-700 focus:outline-none focus:ring-2 focus:ring-slate-400">
                      {#each PM_SIZES as size}
                        <option value={size.field}>{size.label}</option>
                      {/each}
                    </select>
                  </label>
                </div>
                <p class="card-note">{pmSize.note}</p>
              </div>
              <LineChart data={pmassShown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="{pmSize.label} (μg/m³)" color="#f59e0b"
                thresholds={pmSize.guidelines} unit="μg/m³" decimals={1}
                yAxisOptions={pmAxisOptions} xAxisOptions={xAxisOptions} />
            </section>
          {:else if id === 'nox'}
            <section class="chart-card" style="border-left-color: #f97316">
              <div class="card-header">
                <h2 class="card-title">NOx</h2>
                <p class="card-note">Nitrogen Oxides index (1–500). Relative to the sensor's 24-hour rolling baseline — a value of 1 means (nearly) no NOx detected. Values above 1 indicate elevated oxidising gases; spikes above 20 are typical of gas cooking or similar sources.</p>
              </div>
              <LineChart data={noxShown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="NOx Index" color="#f97316"
                yAxisOptions={noxAxisOptions} xAxisOptions={xAxisOptions} />
            </section>
          {:else if id === 'hcho'}
            <section class="chart-card" style="border-left-color: #06b6d4">
              <div class="card-header">
                <h2 class="card-title">Formaldehyde (HCHO)</h2>
                <p class="card-note">Warning above 40 ppb averaged over 8 hours, very high above 100 ppb averaged over 1 hour (Health Canada residential guideline).</p>
              </div>
              <LineChart data={hchoShown} onZoom={zoomTo} zoomed={zoomRange !== null} onResetZoom={resetZoom}
                label="HCHO (ppb)" color="#06b6d4"
                thresholds={GUIDELINES.hcho} unit="ppb" decimals={1}
                yAxisOptions={hchoAxisOptions} xAxisOptions={xAxisOptions} />
            </section>
          {/if}
        {/each}
      </div>
      {/if}
    {/if}

    <!-- ── Custom Overlay Chart ─────────────────────────────────────────── -->
    {#if availableLocations.length > 0}
      <div class="bg-white rounded-xl shadow-sm border border-gray-100 p-5">
        <h2 class="text-xs font-semibold text-gray-400 uppercase tracking-wider mb-1">Custom Overlay Chart</h2>
        <p class="text-xs text-gray-400 mb-5">Combine any locations and metrics on one chart. Works best when selected metrics share similar value ranges.</p>

        <div class="mb-4">
          <div class="text-sm font-medium text-gray-600 mb-2">Locations</div>
          <div class="flex flex-wrap gap-2">
            {#each availableLocations as loc}
              <button
                on:click={() => toggleOverlayLocation(loc.location)}
                class="px-4 py-1.5 rounded-full text-sm font-medium transition-colors {overlayLocations.includes(loc.location) ? 'bg-slate-700 text-white' : 'bg-gray-100 text-gray-600 hover:bg-gray-200'}"
              >
                {locationLabel(loc.location)}
              </button>
            {/each}
          </div>
        </div>

        <div class="mb-4">
          <div class="text-sm font-medium text-gray-600 mb-2">Metrics — Left Axis</div>
          <div class="flex flex-wrap gap-2">
            {#each OVERLAY_METRICS as m}
              <button
                on:click={() => toggleOverlayMetric(m.field)}
                class="px-4 py-1.5 rounded-full text-sm font-medium transition-colors {overlayMetrics.includes(m.field) ? 'bg-indigo-600 text-white' : 'bg-gray-100 text-gray-600 hover:bg-gray-200'}"
              >
                {m.label}
              </button>
            {/each}
          </div>
        </div>

        <div class="mb-5">
          <div class="text-sm font-medium text-gray-600 mb-1">Metrics — Right Axis <span class="text-xs font-normal text-gray-400">optional · use for metrics with a different scale</span></div>
          <div class="flex flex-wrap gap-2">
            {#each OVERLAY_METRICS as m}
              <button
                on:click={() => toggleOverlayMetricRight(m.field)}
                class="px-4 py-1.5 rounded-full text-sm font-medium transition-colors {overlayMetricsRight.includes(m.field) ? 'bg-orange-500 text-white' : 'bg-gray-100 text-gray-600 hover:bg-gray-200'}"
              >
                {m.label}
              </button>
            {/each}
          </div>
        </div>

        <div class="flex flex-wrap items-center gap-3 pb-5 border-b border-gray-100">
          <button
            on:click={() => generateOverlay(zoomRange)}
            disabled={overlayLocations.length === 0 || (overlayMetrics.length === 0 && overlayMetricsRight.length === 0) || overlayLoading}
            class="px-5 py-2 rounded-lg text-sm font-semibold bg-slate-700 text-white hover:bg-slate-800 transition-colors disabled:opacity-40 disabled:cursor-not-allowed"
          >
            {overlayLoading ? 'Loading…' : 'Generate Chart'}
          </button>
          <span class="text-xs text-gray-400">
            {#if overlayLocations.length === 0 || (overlayMetrics.length === 0 && overlayMetricsRight.length === 0)}
              Select at least one location and one metric
            {:else}
              {overlayLocations.length} location{overlayLocations.length > 1 ? 's' : ''}
              · {overlayMetrics.length + overlayMetricsRight.length} metric{(overlayMetrics.length + overlayMetricsRight.length) > 1 ? 's' : ''}
              · {overlayLocations.length * (overlayMetrics.length + overlayMetricsRight.length)} series
            {/if}
          </span>
          <div class="flex flex-wrap items-center gap-2 sm:ml-auto">
            <label for="export-detail" class="text-sm text-gray-600">Export</label>
            <select id="export-detail" bind:value={exportDetail}
              class="border border-gray-200 rounded-lg px-2 py-1.5 text-sm text-gray-700 bg-white">
              {#each EXPORT_DETAIL as d}
                <option value={d.seconds}>{d.label}</option>
              {/each}
            </select>
            <button
              on:click={exportCsv}
              disabled={overlayLocations.length === 0 || exportMetricFields.length === 0}
              title="Selected locations and metrics, {exportRangeText}"
              class="px-4 py-2 rounded-lg text-sm font-semibold border border-slate-300 text-slate-700 hover:bg-slate-50 transition-colors disabled:opacity-40 disabled:cursor-not-allowed"
            >
              Export CSV
            </button>
          </div>
          {#if overlayLocations.length > 0 && exportMetricFields.length > 0}
            <p class="w-full text-xs text-gray-400">
              Export covers {exportRangeText}{zoomRange ? ' (the zoomed window)' : ''}, one row per station and {exportDetail === 120 ? 'reading' : 'interval'}.
            </p>
          {/if}
        </div>

        <div class="mt-5">
          {#if overlayLoading}
            <div class="flex flex-col items-center justify-center h-48">
              <div class="spinner mb-3"></div>
              <p class="text-gray-400 text-sm">Fetching overlay data…</p>
            </div>
          {:else if overlayError}
            <div class="bg-red-50 border border-red-200 text-red-700 p-4 rounded-lg text-sm">
              <span class="font-semibold">Error:</span> {overlayError}
            </div>
          {:else if overlaySeries.length > 0}
            <MultiLineChart series={overlaySeries} height={380} {zoomRange} onZoom={zoomTo} onResetZoom={resetZoom} />
          {:else}
            <div class="flex items-center justify-center h-32 bg-gray-50 rounded-lg border border-dashed border-gray-200">
              <p class="text-gray-400 text-sm">Your overlay chart will appear here</p>
            </div>
          {/if}
        </div>
      </div>
    {/if}

  </div>
</main>

<style>
  :global(body) {
    background-color: #f8fafc;
    color: #111827;
  }

  .chart-card {
    background: white;
    border-radius: 0.75rem;
    box-shadow: 0 1px 3px rgba(0,0,0,0.06), 0 1px 2px rgba(0,0,0,0.04);
    border: 1px solid #f1f5f9;
    border-left: 4px solid #cbd5e1;
    overflow: hidden;
    padding: 1.25rem 1.25rem 0.75rem;
  }

  .card-header {
    margin-bottom: 0.5rem;
  }

  /* Arrange charts */
  .arrange-list {
    position: relative;  /* rows' offsetTop is measured from the list */
    display: flex;
    flex-direction: column;
    gap: 0.375rem;
  }

  .arrange-row {
    display: flex;
    align-items: center;
    gap: 0.5rem;
    padding: 0.25rem 0.375rem 0.25rem 0.25rem;
    background: white;
    border: 1px solid #e5e7eb;
    border-left: 4px solid #cbd5e1;
    border-radius: 0.5rem;
    user-select: none;
    -webkit-user-select: none;
    cursor: grab;
  }

  .arrange-row:not(.dragging) {
    transition: transform 150ms ease, box-shadow 150ms ease;
  }

  .arrange-row.dragging {
    position: relative;
    z-index: 10;
    cursor: grabbing;
    box-shadow: 0 8px 20px rgba(15, 23, 42, 0.15);
  }

  .grip, .move {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    border-radius: 0.375rem;
    color: #9ca3af;
  }

  .grip {
    width: 2.25rem;
    height: 2.25rem;
    touch-action: none;  /* a drag from the handle moves the chart, not the page */
    cursor: inherit;
  }

  .move {
    width: 2rem;
    height: 2rem;
    cursor: pointer;
  }

  .grip:hover, .move:hover:not(:disabled) {
    color: #374151;
    background: #f3f4f6;
  }

  .move:disabled {
    opacity: 0.3;
    cursor: default;
  }

  .grip:focus-visible, .move:focus-visible {
    outline: 2px solid #94a3b8;
    outline-offset: 1px;
  }

  .card-title {
    font-size: 0.9375rem;
    font-weight: 600;
    color: #374151;
  }

  .card-note {
    font-size: 0.75rem;
    color: #9ca3af;
    margin-top: 0.25rem;
    line-height: 1.5;
  }

  .spinner {
    width: 2rem;
    height: 2rem;
    border: 3px solid #e2e8f0;
    border-top-color: #475569;
    border-radius: 50%;
    animation: spin 0.8s linear infinite;
  }

  @keyframes spin {
    to { transform: rotate(360deg); }
  }
</style>

