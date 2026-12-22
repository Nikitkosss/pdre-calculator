# Структура базы данных

СУБД: PostgreSQL с расширением PostGIS. Полный DDL: [`schema.sql`](schema.sql).

В формулу входят подтверждённые площадь и длина. Рядом можно хранить контур площадки и трек участка. Геометрия необязательна: парк без GIS-слоя всё равно считает ёмкость по паспортным измерениям.

## Зачем такие группы таблиц

| Группа | Таблицы | Зачем |
| --- | --- | --- |
| Нормативы | `methodology_edition`, `area_norm`, `zone_coefficient`, `season_coefficient` | таблицы приказа живут в редакции методики, а не в коде экрана |
| Парк | `protected_area`, `functional_zone`, `park_membership` | дата создания включает страховочные правила; зона задаёт `Iz` и `Is` |
| Объекты | `tourist_object`, `areal_measure`, `route_profile`, `route_segment` | площадной объект и маршрут хранятся раздельно, потому что формулы BCC разные |
| Год расчёта | `staffing_year`, `infrastructure_item`, `monitoring_year`, `visitor_survey`, `permit_stats`, `complaint_stats` | коэффициенты считаются из рядов, а не вводятся готовым числом без основания |
| Расчёт | `calculation_run`, `calculation_object_result` | черновик и утверждённый снимок |
| Установление | `established_capacity` | расчёт парка и решение органа — разные факты |
| След | `evidence_file`, `audit_event` | чем подтверждены исходные данные и кто утвердил цифру |

## Связи

```mermaid
erDiagram
  methodology_edition ||--o{ area_norm : contains
  methodology_edition ||--o{ zone_coefficient : contains
  methodology_edition ||--o{ season_coefficient : contains
  protected_area ||--o{ functional_zone : has
  protected_area ||--o{ tourist_object : has
  functional_zone ||--o{ tourist_object : locates
  tourist_object ||--o{ areal_measure : measured_as
  tourist_object ||--o| route_profile : described_by
  tourist_object ||--o{ route_segment : consists_of
  protected_area ||--o{ staffing_year : reports
  protected_area ||--o{ infrastructure_item : has
  protected_area ||--o{ monitoring_year : observes
  protected_area ||--o{ visitor_survey : surveys
  protected_area ||--o{ permit_stats : issues
  protected_area ||--o{ complaint_stats : receives
  protected_area ||--o{ calculation_run : calculates
  methodology_edition ||--o{ calculation_run : applied_in
  calculation_run ||--o{ calculation_object_result : details
  tourist_object ||--o{ calculation_object_result : scored
  calculation_run ||--o{ established_capacity : may_support
  app_user ||--o{ park_membership : accesses
  protected_area ||--o{ park_membership : grants
```

## Решения, которые стоит проговорить

**Почему коэффициенты не хранятся готовым числом в карточке объекта.** Приказ № 688 считает их из рядов: дни закрытия, доли эрозии, выборка опроса, разрешения. Если хранить только `0,87`, через год нельзя проверить, откуда оно взялось.

**Почему `monitoring_year.payload` — JSONB.** У восьми экологических факторов разный состав полей. Общая часть вынесена в колонки: парк, год, фактор, признак документированных данных. Состав `Lm` и `Tm` проверяет приложение по `factor_code`.

**Почему снимок лежит в `calculation_run`.** После утверждения отчёт не должен зависеть от текущей площади пляжа. `input_snapshot` и `result_snapshot` копируют всё, что вошло в цифру.

**Почему есть `established_capacity`.** Правила разделяют расчёт учреждения и установление ёмкости уполномоченным органом. Смешивать эти факты в одном поле статуса нельзя.

**Почему PostGIS есть, а расчёт всё равно идёт по числу.** Площадь и длина — пространственные величины, поэтому контур и трек хранятся в PostGIS. Правила требуют документально подтверждённые данные. Система может посчитать `ST_Area(geom::geography)` и `ST_Length(track::geography)`, но в формулу попадает число с явным источником. `ST_Area` в SRID 4326 без приведения к `geography` даёт квадратные градусы и не используется. Утверждённый снимок хранит число, источник и производные из геометрии, если они были.

## Ограничения целостности, которые держит приложение

DDL закрывает простые проверки. Предметные правила проверяет сервис перед утверждением:

- для маршрута `scheduled` и `autonomous` у каждого участка задана скорость;
- выборка опроса удовлетворяет норме 10% / 1000, иначе применяется страховочное правило и это видно в результате;
- объект заповедной зоны может быть в реестре, но его RCC равен 0;
- в сумму парка входят только объекты с `included_in_sum = true`;
- утверждённый прогон нельзя обновить, только заменить новым;
- если загружен контур или трек, геометрия не пуста и имеет SRID 4326; валидность проверяет триггер `ST_IsValid`, потому что эту функцию нельзя поставить в `CHECK`;
- `area_m2` и `length_km` не подставляются из геометрии без подтверждения сотрудника.
