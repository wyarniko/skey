# skey — план версий

Платформа: macOS 13+, Swift, AppKit + SwiftUI для настроек. Ядро: `CGEventTap` для перехвата
клавиш, `AXUIElement` для дерева элементов, `CGEvent` для эмуляции мыши и колеса,
неактивирующиеся `NSPanel` для overlay на каждом дисплее.

### MVP (v0.1) — четыре режима и базовые настройки

1. **Приложение в menu bar**: иконка, меню с режимами, настройками и выходом; запрос
   Accessibility permission с инструкцией; запуск при логине (`SMAppService`).
2. **Хоткеи**: запись шортката в настройках, глобальная регистрация, модификатор-only
   и `tap` (нажать и отпустить); пока режим активен, event tap глотает
   клавиатуру и отдаёт её обратно по `Esc`.
3. **Hint mode**:
   - обход AX-дерева frontmost-приложения с таймаутом, фильтр кликабельных ролей;
     menu bar и status bar; для Chromium/Electron — включение `AXManualAccessibility`;
   - overlay с метками, алфавит без префиксов (как в Vimium), фильтрация при вводе,
     подсветка введённой части;
   - действия: левый клик, двойной, правый, ⌘-клик, клик с удерживаемыми модификаторами,
     наведение без клика; выбор действия до ввода метки;
   - chain clicks (режим не закрывается), автоотключение в текстовых полях;
   - ignored apps.
4. **Scroll mode**: поиск областей прокрутки, рамка активной области,
   `h/j/k/l`, `Shift` для dash, `d/u`, `gg/G`, `Tab` и цифры для переключения областей,
   горизонтальная прокрутка, настройка скоростей и реверса.
5. **Grid mode**: два уровня + subgrid, настраиваемые наборы клавиш и размеры,
   `Space` в центр ячейки, `Backspace`, все 5 кнопок, double/triple, move, drag с drop,
   клик с модификаторами, continuous mode, перенос на другой монитор.
6. **Настройки** (SwiftUI): хоткеи, алфавит меток, размер и тема меток, параметры сетки,
   скорости прокрутки, ignored apps, запуск при логине. Хранение в JSON в
   `~/Library/Application Support/skey/config.json`, чтобы можно было править руками.

### v0.2

- **Free mode** с easing и множителями скорости, точка-индикатор у курсора, автовыключение.
- **Search mode** (Spotlight-подобный поиск элементов по тексту).
- **Nudges** в subgrid и пресет «quick select + free mode».
- **Mission Control**: метки на окнах; режим переключения окон одной буквой.
- **URL scheme** `skey://hints`, `skey://grid`, `skey://scroll`, `skey://free`, `skey://toggle`
  и CLI для Raycast, Karabiner, skhd.
- Несколько мониторов: метки на дисплее с курсором или на всех, конфиг сетки на монитор.
- Звуки, вернуть курсор после клика, скрыть курсор после клика.
- Hyperkey и `CapsLock → Hyperkey` встроенным переназначением.
- Автоперевод дефолтов под раскладку пользователя.

### v0.3 — зрелость

- Полная кастомизация стиля overlay: цвета, прозрачность, шрифты, фон символов, пресеты.
  **Сделано:** вкладка Appearance с живым превью и ключ `appearance` в `config.json`. Четыре пресета и
  свой стиль поверх выбранного пресета. Настраиваются клетки сетки, линии, буквы, плашки, шрифт,
  курсор по действию, метки хинтов и точка свободного режима. Подробности в README («Оформление») и в `ARCHITECTURE.md` («Appearance»).
- Custom actions: хоткей меняет любую настройку, с toast.
- Per-app overrides: свои хоткеи, алфавит, области прокрутки для конкретного приложения.
- История кликов, повтор последнего действия, детерминированные метки с ранжированием по частоте.
- Копирование текста элемента в буфер.
- Hooks до/после действия и JSON-IPC для автоматизации и агентов.
- Автообновление (Sparkle), Homebrew cask, диагностика (`--doctor`, проверка Secure Input).

### Технические заметки для реализации

- Разрешения: `AXIsProcessTrustedWithOptions` для AX и event tap; без него event tap не создаётся.
- Secure Input (поля паролей) блокирует event tap — показывать предупреждение, а не молча не работать.
- Web-контент Chromium/Electron появляется в AX-дереве только после установки атрибута
  `AXManualAccessibility` (или `AXEnhancedUserInterface`) у application element; снять при выходе,
  иначе браузер замедляется — именно это чинил Homerow 1.5.3.
- Обход AX-дерева делать в фоне с лимитом времени и глубины, иначе зависания при тысячах элементов
  (Homerow #189). Кэшировать по окну, обновлять инкрементально для chain clicks.
- Клик: `CGEvent(mouseEventSource:mouseType:mouseCursorPosition:mouseButton:)` пара down/up,
  `setIntegerValueField(.mouseEventClickState)` для double/triple, `flags` для модификаторов;
  запасной вариант `AXUIElementPerformAction(kAXPressAction)` для элементов, которые не реагируют
  на синтетический клик.
- Прокрутка: `CGEvent(scrollWheelEvent2Source:units:.pixel…)`, учитывать «natural scrolling»
  и сторонние утилиты вроде Mos.
- Overlay: `NSPanel` с `.nonactivatingPanel`, `ignoresMouseEvents = true`, уровень выше
  `.statusBar`, `collectionBehavior` `.canJoinAllSpaces` + `.fullScreenAuxiliary`,
  по одному окну на `NSScreen`.
- Алфавит меток: генерировать как префиксно-свободный код, располагать чаще используемые
  короткие метки ближе к центру экрана или к фокусу.
- Open source референсы: Neru (Go, MIT, hints + recursive grid + bisect + scroll),
  Scoot (Swift, hints + grid + freestyle), Vimac (Swift, архив, автор тот же, что у Homerow),
  Shortcat, keymouse (Rust), Mousio.
