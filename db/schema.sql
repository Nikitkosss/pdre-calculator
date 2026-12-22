-- Калькулятор ПДРЕ. Логическая схема PostgreSQL + PostGIS для первой версии.
-- Это проектная схема, не миграция Django.
-- В формулу входят подтверждённые площадь и длина.
-- Контур и трек хранятся рядом и могут предложить эти числа, но не подменяют их молча.

CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS postgis;

-- ---------------------------------------------------------------------------
-- Нормативы
-- ---------------------------------------------------------------------------

CREATE TABLE methodology_edition (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    code            text NOT NULL UNIQUE,          -- например 'pp-1811/mn-688-2026'
    title           text NOT NULL,
    decree_ref      text NOT NULL,                 -- 'ПП РФ № 1811 от 31.10.2023'
    order_ref       text NOT NULL,                 -- 'Приказ Минприроды № 688 от 08.12.2025'
    valid_from      date NOT NULL,
    valid_to        date,
    rounding_policy text NOT NULL DEFAULT 'floor',
    notes           text,
    CHECK (valid_to IS NULL OR valid_to >= valid_from)
);

CREATE TABLE area_norm (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    edition_id      uuid NOT NULL REFERENCES methodology_edition(id),
    table_no        smallint NOT NULL CHECK (table_no IN (1, 2, 3)),
    object_kind     text,                          -- для таблицы 1: beach_sand, museum_art, ...
    natural_zone    text,                          -- для таблицы 2
    forest_group    text,                          -- для таблицы 3
    stand_age       text,                          -- young / middle / old
    soil_moisture   text,                          -- drained / wet
    an_m2           numeric(12, 2) NOT NULL CHECK (an_m2 > 0),
    notes           text
);

CREATE TABLE zone_coefficient (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    edition_id      uuid NOT NULL REFERENCES methodology_edition(id),
    pa_category     text NOT NULL,                 -- national_park, zapovednik, other
    zone_code       text NOT NULL,                 -- strict, specially_protected, recreation, ...
    iz              numeric(6, 3) NOT NULL CHECK (iz >= 0),
    UNIQUE (edition_id, pa_category, zone_code)
);

CREATE TABLE season_coefficient (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    edition_id      uuid NOT NULL REFERENCES methodology_edition(id),
    pa_category     text NOT NULL,
    zone_code       text NOT NULL,
    season          text NOT NULL CHECK (season IN ('spring', 'summer', 'autumn', 'winter', 'all')),
    is_coeff        numeric(6, 3) NOT NULL CHECK (is_coeff >= 0),
    UNIQUE (edition_id, pa_category, zone_code, season)
);

-- ---------------------------------------------------------------------------
-- Доступ и парк
-- ---------------------------------------------------------------------------

CREATE TABLE app_user (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    email           text NOT NULL UNIQUE,
    full_name       text NOT NULL,
    is_active       boolean NOT NULL DEFAULT true,
    created_at      timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE protected_area (
    id                      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name                    text NOT NULL,
    category                text NOT NULL,         -- national_park / zapovednik / other_federal
    managing_org_name       text NOT NULL,
    established_on          date NOT NULL,
    has_settlements_nearby  boolean NOT NULL DEFAULT false,
    baikal_central_zone     boolean NOT NULL DEFAULT false,
    created_at              timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE park_membership (
    user_id         uuid NOT NULL REFERENCES app_user(id),
    park_id         uuid NOT NULL REFERENCES protected_area(id),
    role            text NOT NULL CHECK (role IN ('operator', 'methodist', 'head', 'viewer')),
    PRIMARY KEY (user_id, park_id, role)
);

CREATE TABLE functional_zone (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id         uuid NOT NULL REFERENCES protected_area(id),
    name            text NOT NULL,
    zone_code       text NOT NULL,
    UNIQUE (park_id, name)
);

-- ---------------------------------------------------------------------------
-- Туристские объекты
-- ---------------------------------------------------------------------------

CREATE TABLE tourist_object (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    zone_id             uuid REFERENCES functional_zone(id),
    name                text NOT NULL,
    object_class        text NOT NULL CHECK (object_class IN ('areal', 'linear')),
    linear_regime       text CHECK (linear_regime IN ('open', 'scheduled', 'autonomous')),
    area_norm_kind      text,                      -- ключ таблицы 1 либо 'unimproved_nature'
    natural_zone        text,
    forest_group        text,
    stand_age           text,
    soil_moisture       text,
    is_active           boolean NOT NULL DEFAULT true,
    notes               text,
    CHECK (
        (object_class = 'areal' AND linear_regime IS NULL)
        OR (object_class = 'linear' AND linear_regime IS NOT NULL)
    )
);

CREATE TABLE areal_measure (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    object_id           uuid NOT NULL REFERENCES tourist_object(id),
    area_m2             numeric(14, 2) NOT NULL CHECK (area_m2 > 0), -- значение для формулы
    area_source         text NOT NULL CHECK (area_source IN ('passport', 'survey', 'geometry', 'manual')),
    geom                geometry(MultiPolygon, 4326), -- необязательный контур в WGS 84
    geom_area_m2        numeric(14, 2) CHECK (geom_area_m2 IS NULL OR geom_area_m2 > 0),
    hours_open          numeric(5, 2) NOT NULL CHECK (hours_open > 0 AND hours_open <= 24),
    avg_stay_hours      numeric(5, 2) NOT NULL CHECK (avg_stay_hours > 0),
    measured_on         date NOT NULL,
    source_note         text NOT NULL,             -- паспорт объекта, обмер, кадастр, файл контура
    valid_from          date NOT NULL,
    valid_to            date,
    CHECK (geom IS NULL OR NOT ST_IsEmpty(geom)),
    CHECK (
        (geom IS NULL AND geom_area_m2 IS NULL)
        OR (geom IS NOT NULL AND geom_area_m2 IS NOT NULL)
    )
);

CREATE TABLE route_profile (
    object_id           uuid PRIMARY KEY REFERENCES tourist_object(id),
    group_size          numeric(6, 2) NOT NULL CHECK (group_size > 0),
    days_on_route       numeric(6, 2) NOT NULL CHECK (days_on_route > 0),
    daylight_hours      numeric(5, 2) NOT NULL CHECK (daylight_hours > 0)
);

CREATE TABLE route_segment (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    object_id           uuid NOT NULL REFERENCES tourist_object(id),
    day_index           integer NOT NULL CHECK (day_index >= 1),
    name                text,
    length_km           numeric(8, 3) NOT NULL CHECK (length_km > 0), -- значение для формулы
    length_source       text NOT NULL CHECK (length_source IN ('passport', 'survey', 'geometry', 'manual')),
    track               geometry(LineString, 4326), -- необязательный трек участка в WGS 84
    track_length_km     numeric(8, 3) CHECK (track_length_km IS NULL OR track_length_km > 0),
    group_spacing_km    numeric(8, 3) NOT NULL CHECK (group_spacing_km > 0),
    travel_hours        numeric(5, 2) NOT NULL CHECK (travel_hours > 0),
    speed_kmh           numeric(6, 3),             -- обязательно для scheduled и autonomous
    source_note         text NOT NULL,
    UNIQUE (object_id, day_index),
    CHECK (track IS NULL OR NOT ST_IsEmpty(track)),
    CHECK (
        (track IS NULL AND track_length_km IS NULL)
        OR (track IS NOT NULL AND track_length_km IS NOT NULL)
    )
);

-- ---------------------------------------------------------------------------
-- Данные года расчёта
-- ---------------------------------------------------------------------------

CREATE TABLE staffing_year (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    as_of_year          integer NOT NULL,          -- год, предшествующий году расчёта
    fact_units          numeric(8, 2) NOT NULL CHECK (fact_units >= 0),
    planned_units       numeric(8, 2) NOT NULL CHECK (planned_units > 0),
    source_note         text NOT NULL,
    UNIQUE (park_id, as_of_year)
);

CREATE TABLE infrastructure_item (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    name                text NOT NULL,
    kind                text NOT NULL,             -- trail, toilet, cordon, visitor_center, ...
    is_present          boolean NOT NULL,
    needed_in_3_years   boolean NOT NULL,
    as_of_year          integer NOT NULL,
    source_note         text
);

CREATE TABLE monitoring_year (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    object_id           uuid REFERENCES tourist_object(id), -- NULL = данные уровня парка
    calc_year           integer NOT NULL,
    factor_code         text NOT NULL,             -- fire, weather, flood, erosion, soil, landscape, water, species
    payload             jsonb NOT NULL,            -- Lm/Tm величины фактора
    has_documented_data boolean NOT NULL,
    source_note         text,
);

CREATE UNIQUE INDEX idx_monitoring_park_factor
    ON monitoring_year (park_id, calc_year, factor_code)
    WHERE object_id IS NULL;

CREATE UNIQUE INDEX idx_monitoring_object_factor
    ON monitoring_year (park_id, object_id, calc_year, factor_code)
    WHERE object_id IS NOT NULL;

CREATE TABLE visitor_survey (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    calc_year           integer NOT NULL,
    visitors_prev_year  integer NOT NULL CHECK (visitors_prev_year >= 0),
    respondents         integer NOT NULL CHECK (respondents >= 0),
    dissatisfied_expect integer NOT NULL CHECK (dissatisfied_expect >= 0),
    dissatisfied_service integer NOT NULL CHECK (dissatisfied_service >= 0),
    dissatisfied_manage integer NOT NULL CHECK (dissatisfied_manage >= 0),
    dissatisfied_density integer NOT NULL CHECK (dissatisfied_density >= 0),
    conducted_on        date,
    source_note         text,
    UNIQUE (park_id, calc_year)
);

CREATE TABLE permit_stats (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    calc_year           integer NOT NULL,
    permits_prev_year   integer NOT NULL CHECK (permits_prev_year >= 0),
    permits_avg_3y      numeric(12, 2) NOT NULL CHECK (permits_avg_3y >= 0),
    source_note         text NOT NULL,
    UNIQUE (park_id, calc_year)
);

CREATE TABLE complaint_stats (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    calc_year           integer NOT NULL,
    local_complaints    integer NOT NULL CHECK (local_complaints >= 0),
    local_appeals_total integer NOT NULL CHECK (local_appeals_total >= 0),
    visitor_complaints  integer NOT NULL CHECK (visitor_complaints >= 0),
    visitor_appeals_total integer NOT NULL CHECK (visitor_appeals_total >= 0),
    source_note         text,
    UNIQUE (park_id, calc_year)
);

CREATE TABLE evidence_file (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    object_id           uuid REFERENCES tourist_object(id),
    kind                text NOT NULL,
    file_name           text NOT NULL,
    stored_path         text NOT NULL,
    uploaded_by         uuid NOT NULL REFERENCES app_user(id),
    uploaded_at         timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- Расчёт
-- ---------------------------------------------------------------------------

CREATE TABLE calculation_run (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    edition_id          uuid NOT NULL REFERENCES methodology_edition(id),
    calc_year           integer NOT NULL,
    time_unit           text NOT NULL CHECK (time_unit IN ('day', 'month', 'season', 'year')),
    season              text CHECK (season IN ('spring', 'summer', 'autumn', 'winter')),
    period_days         integer NOT NULL CHECK (period_days > 0),
    status              text NOT NULL CHECK (status IN ('draft', 'in_review', 'approved', 'superseded')),
    overlap_decision    text,                      -- решение методиста по пересечениям объектов
    input_snapshot      jsonb,                     -- заполняется при утверждении
    result_snapshot     jsonb,
    rcc_park            integer,
    created_by          uuid NOT NULL REFERENCES app_user(id),
    approved_by         uuid REFERENCES app_user(id),
    created_at          timestamptz NOT NULL DEFAULT now(),
    approved_at         timestamptz,
    CHECK (
        (status <> 'approved')
        OR (input_snapshot IS NOT NULL AND result_snapshot IS NOT NULL AND rcc_park IS NOT NULL AND approved_at IS NOT NULL)
    )
);

CREATE TABLE calculation_object_result (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    run_id              uuid NOT NULL REFERENCES calculation_run(id) ON DELETE CASCADE,
    object_id           uuid NOT NULL REFERENCES tourist_object(id),
    included_in_sum     boolean NOT NULL DEFAULT true,
    bcc                 integer NOT NULL,
    pcc                 integer NOT NULL,
    rcc                 integer NOT NULL,
    coefficients        jsonb NOT NULL,            -- все Cf, Au, Rf, g_p, пояснения страховок
    UNIQUE (run_id, object_id)
);

CREATE TABLE established_capacity (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid NOT NULL REFERENCES protected_area(id),
    run_id              uuid REFERENCES calculation_run(id),
    authority_name      text NOT NULL,
    established_on      date NOT NULL,
    rcc_park            integer NOT NULL,
    document_note       text NOT NULL
);

CREATE TABLE audit_event (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    park_id             uuid REFERENCES protected_area(id),
    actor_id            uuid REFERENCES app_user(id),
    event_type          text NOT NULL,
    entity_type         text NOT NULL,
    entity_id           uuid,
    payload             jsonb,
    created_at          timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_object_park ON tourist_object(park_id);
CREATE INDEX idx_run_park_year ON calculation_run(park_id, calc_year, created_at DESC);
CREATE INDEX idx_monitoring_park_year ON monitoring_year(park_id, calc_year);
CREATE INDEX idx_audit_park_time ON audit_event(park_id, created_at DESC);
CREATE INDEX idx_areal_measure_geom ON areal_measure USING GIST (geom);
CREATE INDEX idx_route_segment_track ON route_segment USING GIST (track);

-- ST_IsValid нельзя ставить в CHECK: функция STABLE, а CHECK требует IMMUTABLE.
CREATE FUNCTION enforce_valid_geometry() RETURNS trigger AS $$
BEGIN
    IF TG_TABLE_NAME = 'areal_measure' AND NEW.geom IS NOT NULL AND NOT ST_IsValid(NEW.geom) THEN
        RAISE EXCEPTION 'areal_measure.geom is invalid';
    END IF;
    IF TG_TABLE_NAME = 'route_segment' AND NEW.track IS NOT NULL AND NOT ST_IsValid(NEW.track) THEN
        RAISE EXCEPTION 'route_segment.track is invalid';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_areal_measure_geom_valid
    BEFORE INSERT OR UPDATE OF geom ON areal_measure
    FOR EACH ROW EXECUTE FUNCTION enforce_valid_geometry();

CREATE TRIGGER trg_route_segment_track_valid
    BEFORE INSERT OR UPDATE OF track ON route_segment
    FOR EACH ROW EXECUTE FUNCTION enforce_valid_geometry();

-- Площадь и длина считаются в метрах, не в градусах.
-- geometry(4326) хранит контур и трек; измерение идёт через geography.
-- Пример для приложения:
--   geom_area_m2    = ST_Area(geom::geography)
--   track_length_km = ST_Length(track::geography) / 1000
-- ST_Area(geom) для SRID 4326 даёт квадратные градусы и в расчёт не используется.
