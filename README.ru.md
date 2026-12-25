# Roblox MeshOptimizer

Конвертер моделей из обычных `Part` в оптимизированные `MeshPart` с сохранением внешнего вида (цвета, `Plastic` + `Studs`/`Universal`/`Inlet`/`Weld`/`Glue`, `SmoothPlastic`, `Neon`, кастомные `MaterialVariant`, прозрачность, отражения, тени, коллизии, атрибуты, теги, свет/партиклы/скрипты).

## Результаты на реальной карте
- **935 моделей** (`91` уникальный шаблон в `10` биомах + арки)
- **27 863 `Part` -> 2 362 `MeshPart` (−91.5%)**
- **33 060 -> 28 754 треугольников** на уникальных шаблонах (−13.0%)
- **0.00065 студа** максимальное смещение bounding box

## Установка
1. Скачайте `MeshOptimizer.rbxmx` из **Releases**.
2. Скопируйте файл в `%LOCALAPPDATA%\Roblox\Plugins\` (Windows) или `~/Documents/Roblox/Plugins/` (macOS).
3. Перезапустите Roblox Studio — кнопка **MeshOptimizer** появится во вкладке **Plugins**.

## Использование
1. Для постоянных облачных мешей опубликуйте плейс и включите `File -> Studio Settings -> Advanced -> Allow Local Plugins To Create Assets`.
2. Выделите модели (`Model`) или папку (`Folder` + галочка **Use children of selected Folder**).
3. Оставьте **CloneOnly** для безопасного теста в `workspace.OptimizedDecorations` (при снятой галочке и включённом **Dedupe identical templates** оригиналы переносятся в `ServerStorage.AssetBackups.PreMeshDecor`).
4. Нажмите **Convert Selected**. Все операции поддерживают `Ctrl+Z`.
5. Для смены поверхности без пересборки выберите пресет (`Studs` / `Universal` / `Inlet` / `Weld` / `Glue`) и нажмите **Swap Surface on Selection**.

Подробный разбор калибровки `Plastic` + `Studs` и создания карт под новые материалы: [`docs/MATERIALS_GUIDE.ru.md`](docs/MATERIALS_GUIDE.ru.md).

## Лицензия
MIT — [`LICENSE`](LICENSE).
