# BRSH Ruler by BRSH lab — Mesh to B-Rep Objects

STL → STEP. Powered by mtbo. [Install on macOS with Blender](INSTALL.md) · [macOS user guide](gui/README.md)

[Версия для macOS](gui/README.md) с 3D-просмотром и экспортом STEP.

## Intended use / Назначение

BRSH Ruler is experimental software for general-purpose 3D geometry processing,
engineering research, and education. It is not intended for medical use.
Do not use it to diagnose or treat patients, plan clinical procedures,
design patient-specific implants or surgical guides for clinical use, or make
decisions about patient care. Its outputs have not been clinically validated.

BRSH Ruler — экспериментальная программа для работы с 3D-геометрией,
инженерных исследований и обучения. Она не предназначена для медицинского
применения. Не используйте её для диагностики, лечения, клинического
планирования, разработки имплантов или хирургических шаблонов для
клинического применения и принятия решений о помощи пациентам.
Результаты программы не прошли клиническую валидацию.

## 0.9.14 · [Что нового](CHANGELOG.md)

Сегментация выбранных костных структур, раздельные пространства STL и STEP, пакетная конвертация, редактирование CAD-поверхностей и новые экспериментальные инструменты построения шаблонов. [Демонстрационные данные и инструкции](docs/guide-sleeves.md).

### Пример результата / Example result

Демонстрация сегментированной геометрии таза и позвоночника после конвертации STL → STEP. Виды результата в Plasticity; примеры показывают геометрию, а не клиническую точность.

| Результат сегментации и конвертации | STEP в Plasticity |
| --- | --- |
| ![Segmented geometry converted to STEP](docs/screenshots/segmentation-result.png) | ![STEP geometry in Plasticity](docs/screenshots/step-in-plasticity.png) |

### Установка через ИИ-агента на Mac с Apple Silicon

Скопируйте запрос агенту с доступом к терминалу вашего Mac.

> Установи BRSH Ruler из https://github.com/brsh-lab/ruler на мой Mac. Прочитай AGENTS.md и INSTALL.md. Используй постоянную папку, запусти ./install.sh, проверь сборку и открой приложение. Отдельно сообщи, готовы ли Blender и сегментация через 3D Slicer. Для проверок используй только синтетические данные.

Для самостоятельной установки из корня репозитория выполните `./install.sh`. [Зависимости и проверка](INSTALL.md).

## Quick start / Быстрый старт

- [Installation on macOS](INSTALL.md) includes a ready-to-copy request for an AI agent.
- [Agent installation and verification](AGENTS.md) has the complete build and smoke-test workflow.
- License: [MIT](LICENSE) for the Ruler source, with [separate licenses](THIRD_PARTY_NOTICES.md) for Blender Python scripts and bundled fonts.

## Engineering notes

BRSH Ruler 0.9.14 includes a native macOS interface for STL-to-STEP
conversion, measurement, drawing, CAD, and DICOM viewing. The conversion
engine uses C++17 and can run Blender QuadriFlow for quad reconstruction.
The engineering notes below document earlier experiments and their
fixture-specific results.

```sh
make test
python3 tools/convert.py /absolute/path/input.stl /absolute/path/new-output-folder
```

Further reading: [NURBS and STEP](docs/NURBS_STEP.md) and
[global remeshing](docs/GLOBAL_REMESH.md).

## История этапов


Добавлен глобальный блочный атлас `ou-global`, собственный BVH проекции,
диагностика несоседних пересечений и адаптивный контроль расстояний.
Один тестовый сегмент полностью прошёл экспериментальный геометрический
протокол при 0.25 мм. Описанный ниже этап 0.5 проверяет только квад-сетку;
поверхности и STEP реализованы в текущем этапе 0.6.

```sh
make test
./build/ou-global input.stl build/quad-01 12000 2 40
python3 tools/verify_global.py input.stl build/quad-01.obj 0.25 build/quad-01-check
```

Обязательные ограничения и критерии: [docs/GLOBAL_REMESH.md](docs/GLOBAL_REMESH.md).
Поверхности, STEP и повторная проверка точности описаны в NURBS_STEP.md.

## Ранее реализованные инструменты

### Локальные участки и диагностика (0.4)

Цель: STL → согласованные ряды квадов по поверхности → в дальнейшем SubD,
NURBS и STEP. Текущая версия — консольный исследовательский прототип C++17,
без внешних геометрических библиотек и без графического интерфейса.

**`ou-patch` строит локальный участок. Для всей замкнутой поверхности теперь
используется отдельный путь `ou-global`, описанный выше.**

## Открыть и собрать

Откройте `Quadloom.code-workspace` в VS Code.

- **Cmd+Shift+B** — сборка.
- **Terminal → Run Task → OU: Test** — все тесты.
- **OU: Structured open patch** — построить локальный участок по точке XYZ.
- **OU: Direction field (diagnostic only)** — рассчитать только направления.
- **OU: Baseline QuadRemesh STL** — ранний ненаправленный алгоритм для сравнения.

Clang и Make на текущем Mac найдены, сборка и тесты выполнены.
Рекомендованные расширения перечислены в `.vscode/extensions.json`;
для сборки они не обязательны. F5 требует CodeLLDB и пока запускает отдельный
пример сглаживания куба. При повторной отладке задайте новый выходной файл.

## Локальный структурированный участок

```sh
make
make test
./build/ou-patch input.stl build/patch-01 seedX seedY seedZ 18 1.5 0 1 0
```

`seedX seedY seedZ` — численные координаты точки выбора на поверхности,
`18` — радиус по графу центров граней, `1.5` — номинальный шаг решётки в мм,
`0 1 0` — начальная направляющая ось Y.

Создаются `patch-01.obj` с настоящими квад-гранями и `patch-01.json`.
Открывайте OBJ поверх исходной модели, сохраняя общие координаты и единицы мм.
Это открытая поверхность, не полный позвонок и не CAD-солид.

Сначала строится четырёхсимметричное поле направлений. На локальном диске
выбираются согласованные U/V, интегрируются координаты, извлекаются целые
клетки решётки; вершины барицентрически поднимаются на исходные треугольники.
Проверяются UV-перевороты и пересечения границы, связность и топология выхода,
вырождение и ориентация треугольников квадов.

На тестовом сегменте получены 184 квада с углами примерно 64–114° и
отношением длин рёбер не более 1.47. Все внутренние вершины имеют степень 4.
Это один проверенный участок. Увеличение его радиуса до 24 мм корректно
отвергнуто из-за недисковой топологии выбранной области.

Граница решётки пока ступенчатая. Размер ячеек приблизительный из-за
искажений параметризации. Вершины на STL не гарантируют совпадение внутренней
поверхности граней с исходником. Полного контроля погрешности и проверки
самопересечений в 3D пока нет.

## Диагностика поля направлений

```sh
./build/ou-field input.stl build/field-01 0 1 0
python3 tools/render_field.py input.stl build/field-01.csv build/field-01.png
```

CSV содержит касательные кресты на исходных гранях. Крестики — направления,
а не готовые рёбра сетки. Одно глобальное направление не заменяет ручные
направляющие и управление переходами по всей анатомической поверхности.

## Ранний baseline

```sh
./build/ou-quadremesh input.stl build/baseline-01 6000 0.25
```

Собственный QEM, жадная рекомбинация треугольников и согласованный переход
к квадам. Этот путь оставлен для сравнения: он не строит нужные пользователю
упорядоченные ряды. Выходы: OBJ, треугольный STL-просмотр и JSON.
`0.25` — порог накопленных плоскостей QEM, не гарантия ошибки поверхности.

## Отдельный прототип сглаживания

```sh
./build/ou-surface examples/cube.obj build/smoothed.obj 2 limit
```

`cage` — подразделённая контрольная сетка, `limit` — вершины на предельной
поверхности Catmull–Clark. Выход — обычный OBJ, не параметрический SubD или NURBS.
Сглаживание не применяется автоматически к QuadRemesh или локальному участку.

## Рабочие пространства

Наведите курсор на выдвижной переключатель вверху окна или нажмите Tab.
Клавиши **7, 8, 9, 0** выбирают конвертор, измерения, чертёж и CAD
соответственно. Основные команды находятся в нижних доках, слои и журнал
открываются справа. Принципы интерфейса описаны в [DESIGN.md](DESIGN.md).

В чертеже **Free Note** ставит текст в произвольной точке листа. Нажатие на
текст готовой выноски или заметки открывает редактирование. В режиме
**Pencil** цвет и толщину можно выбрать в нижнем доке. Каждый штрих
сохраняет свои настройки вместе с проектом.

## Рабочее пространство CAD

Откройте CAD после конвертации STEP. При первом входе загружаются
выделенные результаты или все результаты, если выделения нет.
**Add STEP Results** добавляет остальные тела. **Save Project** сохраняет
сборку в проекте, а **Export STEP** записывает выбранные детали или все тела.

- **Split Body** режет выделенное тело одной плоскостью. Плоскость можно
  сместить, повернуть кольцами, ориентировать по поверхности или выбрать
  из сохранённых измерений. Enter применяет рез.
- **R** включает поворот выделенных тел. Выберите ось и угол либо
  воспользуйтесь кольцами. Enter применяет поворот.
- **Space** фиксирует ориентацию камеры. **F** вписывает видимые тела в кадр.
  Слои открываются справа, **/** изолирует выделенные тела.

Пакет OCP для CAD устанавливается отдельно. Для локальной сборки на Apple
Silicon с Python 3.14 создайте окружение один раз:

```sh
python3 -m venv build/cad-runtime
build/cad-runtime/bin/python -m pip install 'cadquery-ocp-novtk==8.0.1.1.0'
build/cad-runtime/bin/python tests/cad_workspace_test.py
./gui/build.sh
```

В готовом приложении можно указать Python с установленным OCP через
**Choose Python…** или переменную окружения `MTBO_CAD_PYTHON`.

## Независимые проверки и изображения

C++-ядро не зависит от Python. Скрипты ниже используют стандартную библиотеку Python.

```sh
python3 tools/check_patch.py input.stl build/patch-01.obj build/patch-01-validation.json
python3 tools/render_patch.py input.stl build/patch-01.obj build/patch-01.png
python3 tools/check_remesh.py input.stl build/baseline-01.obj build/baseline-01-validation.json
```

Расстояния измеряются выборочно независимым BVH: это не сертифицированный
Hausdorff и не гарантия максимальной ошибки между выборками. Вытянутость
считается отношением наибольшего и наименьшего ребра одной ячейки.

## Общие ограничения

- Вход STL: только binary, максимум 500 000 треугольников.
- Масштаб не угадывается и не изменяется; единицы договора — миллиметры.
- Нет автоматического ремонта входной сетки.
- Собственные исходники не означают новый математический метод:
  QEM, Catmull–Clark, cross fields и сопряжённые градиенты — известные подходы.
- В локальном `ou-patch` нет глобальной сшивки; отдельный `ou-global` сохраняет общие границы заранее. NURBS и STEP реализованы в версии 0.6; см. docs/NURBS_STEP.md.
- Не считать экспериментальный результат проверенной контактной анатомической
  геометрией без независимой оценки точности.

## CMake

Для сборки ядра с оптимизацией используйте конфигурацию Release.
На Apple Silicon нативная сборка включает оптимизацию под процессор хоста.

```sh
cmake -S . -B build-cmake -DCMAKE_BUILD_TYPE=Release
cmake --build build-cmake
ctest --test-dir build-cmake --output-on-failure
```

Подробности: [структурированный ремеш](docs/STRUCTURED_REMESH.md) и [валидация](VALIDATION.md).
