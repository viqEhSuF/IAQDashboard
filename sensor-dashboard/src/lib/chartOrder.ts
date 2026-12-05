// Order of the chart cards on the dashboard. Each browser keeps its own order
// (localStorage), so a phone and a laptop can be arranged differently.

export type ChartId = 'temp' | 'rh' | 'ah' | 'dp' | 'co2' | 'voc' | 'pm' | 'nox' | 'hcho';

// Default order. A chart added in a later version appears after the chart
// listed before it here, even in a browser that saved its own order.
export const CHARTS: { id: ChartId; title: string; color: string }[] = [
  { id: 'temp', title: 'Temperature',         color: '#ef4444' },
  { id: 'rh',   title: 'Humidity',            color: '#3b82f6' },
  { id: 'ah',   title: 'Absolute Humidity',   color: '#0ea5e9' },
  { id: 'dp',   title: 'Dew Point',           color: '#64748b' },
  { id: 'co2',  title: 'CO₂',                 color: '#10b981' },
  { id: 'voc',  title: 'VOC',                 color: '#8b5cf6' },
  { id: 'pm',   title: 'Particulate Matter',  color: '#f59e0b' },
  { id: 'nox',  title: 'NOx',                 color: '#f97316' },
  { id: 'hcho', title: 'Formaldehyde (HCHO)', color: '#06b6d4' },
];

export const DEFAULT_ORDER: ChartId[] = CHARTS.map(c => c.id);

const KEY = 'iaq.chartOrder';

// A saved order, cleaned up: unknown and repeated ids dropped, and any chart
// it lacks put back after the chart that precedes it in the default order.
export function mergeOrder(saved: unknown): ChartId[] {
  if (!Array.isArray(saved)) return [...DEFAULT_ORDER];
  const order: ChartId[] = [];
  for (const id of saved) {
    if (DEFAULT_ORDER.includes(id) && !order.includes(id)) order.push(id);
  }
  DEFAULT_ORDER.forEach((id, i) => {
    if (order.includes(id)) return;
    const before = DEFAULT_ORDER.slice(0, i).reverse().find(p => order.includes(p));
    order.splice(before ? order.indexOf(before) + 1 : 0, 0, id);
  });
  return order;
}

export function loadChartOrder(): ChartId[] {
  try {
    const raw = localStorage.getItem(KEY);
    return mergeOrder(raw ? JSON.parse(raw) : null);
  } catch {
    return [...DEFAULT_ORDER];
  }
}

export function saveChartOrder(order: ChartId[]): void {
  try {
    if (isDefaultOrder(order)) localStorage.removeItem(KEY);
    else localStorage.setItem(KEY, JSON.stringify(order));
  } catch {
    // Storage unavailable (private browsing, full): the order lasts until reload
  }
}

export function isDefaultOrder(order: ChartId[]): boolean {
  return order.length === DEFAULT_ORDER.length && order.every((id, i) => id === DEFAULT_ORDER[i]);
}

// The order with one chart moved to a new position
export function moveChart(order: ChartId[], id: ChartId, to: number): ChartId[] {
  const from = order.indexOf(id);
  to = Math.max(0, Math.min(order.length - 1, to));
  if (from < 0 || from === to) return order;
  const next = order.filter(c => c !== id);
  next.splice(to, 0, id);
  return next;
}
