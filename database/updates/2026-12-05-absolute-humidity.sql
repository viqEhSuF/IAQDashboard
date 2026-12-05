-- Update for systems created from iaq_schema.sql before 2026-12-05.
-- Adds absolute humidity (AH, g/m3) and humidity ratio (HR, grains per pound
-- of dry air) to the dashboard's view, calculated from each reading's
-- corrected temperature and humidity. Readings and corrections are unchanged.
-- Safe to run more than once. Install the matching API and dashboard too
-- (sudo bash ~/IAQDashboard/update.sh does all three).
--
-- Run on the Pi:
--   sudo mariadb buildingData < ~/IAQDashboard/database/updates/2026-12-05-absolute-humidity.sql

USE buildingData;

-- What the dashboard reads: the same column names and units as the old
-- IAQ_SEN55 table (temp and DP in deg F). If the dashboard expects a different
-- name for the timestamp column, change the measured_at alias here.
--  * Temperature and humidity have each station's corrections applied.
--  * Dew point is calculated (Magnus formula) from the corrected temperature
--    and corrected humidity, so all three agree with each other.
--  * Absolute humidity (AH, g/m3) and humidity ratio (HR, grains per pound of
--    dry air) are calculated the same way. HR assumes sea-level air pressure,
--    so it reads about 3.6% low per 1,000 ft of elevation.
CREATE OR REPLACE ALGORITHM = MERGE VIEW sen55_display AS
SELECT
  c.station_id AS location,
  c.station_name,
  c.measured_at,
  ROUND(c.temp_c * 1.8 + 32, 1) AS temp,
  ROUND(c.rh, 1) AS rH,
  ROUND(c.pm1, 1)  AS pmass1,
  ROUND(c.pm25, 1) AS pmass25,
  ROUND(c.pm4, 1)  AS pmass4,
  ROUND(c.pm10, 1) AS pmass10,
  c.voc AS VOC,
  c.nox AS NOx,
  ROUND(c.hcho, 1) AS HCHO,
  ROUND(c.co2, 0)  AS CO2,
  ROUND(IF(c.rh > 0,
           243.12 * (LN(c.rh / 100) + 17.62 * c.temp_c / (243.12 + c.temp_c))
             / (17.62 - (LN(c.rh / 100) + 17.62 * c.temp_c / (243.12 + c.temp_c))),
           NULL) * 1.8 + 32, 1) AS DP,
  -- Water vapour pressure e (hPa) = rh / 100 * 6.112 * EXP(17.62 * T / (243.12 + T)),
  -- the same Magnus formula as dew point, then
  --   AH: absolute humidity, g of water per m3 of air = 216.7 * e / (273.15 + T)
  --   HR: humidity ratio, grains of water per lb of dry air
  --       = 7000 * 0.621945 * e / (P - e), at sea-level pressure P = 1013.25 hPa
  ROUND(216.7 * (c.rh / 100 * 6.112 * EXP(17.62 * c.temp_c / (243.12 + c.temp_c)))
        / (273.15 + c.temp_c), 2) AS AH,
  ROUND(7000 * 0.621945 * (c.rh / 100 * 6.112 * EXP(17.62 * c.temp_c / (243.12 + c.temp_c)))
        / (1013.25 - c.rh / 100 * 6.112 * EXP(17.62 * c.temp_c / (243.12 + c.temp_c))), 1) AS HR
FROM sen55_corrected c;
