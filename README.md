# IronTrack

Трекер силовых тренировок: журнал подходов, личные рекорды, цели, аналитика, карточка тренировки и рейтинг.

- **Веб-приложение (PWA):** https://irontrack-bq1.pages.dev — весь клиент в одном `index.html` без сборщика.
- **iOS-приложение:** нативная оболочка `WKWebView` в `ios/` (Swift, iOS 16+, только iPhone). Журнал (`index.html`) вшит в бандл и стартует мгновенно без сети, сохраняя origin сайта; синхронизация и вход через Telegram / VK / Google / Яндекс работают через сайт, когда он доступен, плюс share-лист для экспорта и офлайн-экран.

## Скачать IPA для iPhone

Непоставляемая (unsigned) сборка публикуется автоматически при каждом пуше в `main`:

**https://github.com/kirya2257/irontrack/releases/latest/download/IronTrack-unsigned.ipa**

Установка на iPhone без Apple Developer-аккаунта: [AltStore](https://altstore.io), [SideStore](https://sidestore.io) или [Sideloadly](https://sideloadly.io) на компьютере (нужен iTunes / Apple Devices из Microsoft Store). Если приложение уже установлено, при обновлении данные сохраняются.

Сборка идёт на macOS-раннере GitHub Actions (`.github/workflows/build-ipa.yml`), подпись отключена (`CODE_SIGNING_ALLOWED=NO`), внутрь IPA кладётся `Payload/IronTrack.app`. Если macOS-раннеры заняты, `retry-ipa.yml` сам перезапускает сборку.

## Что внутри iOS-оболочки

| Файл | Назначение |
|---|---|
| `ios/IronTrack/SitePolicy.swift` | Стартовый URL, список «внутренних» хостов (сайт + OAuth-провайдеры), цвета |
| `ios/IronTrack/WebViewController.swift` | `WKWebView`: загрузка вшитого `index.html` (origin `https://irontrack-bq1.pages.dev`), циклический лоадер `BootLoaderView` вместо полоски прогресса, pull-to-refresh, офлайн-экран с «Повторить», JS-диалоги, синхронизация темы со статус-баром, share-лист для `<a download>` |
| `ios/IronTrack/PopupViewController.swift` | Всплывающее окно `window.open` с сохранением `window.opener` — для Telegram Login Widget и VK ID |
| `ios/IronTrack/AppDelegate.swift`, `SceneDelegate.swift` | Точка входа, окно |
| `ios/IronTrack.xcodeproj` | Xcode-проект (схема `IronTrack`) |
| `.github/workflows/telegram-whoami.yml` | Ручной workflow: печатает `@username` бота из секрета `TELEGRAM_BOT_TOKEN` (сам токен не выводится) |

## Веб и бэкенд

- `index.html`, `manifest.json`, `_headers`, `icons/` — статика Cloudflare Pages (проект `irontrack`).
- `cloud/functions/api/[[path]].js` — API Cloudflare Pages Functions: OAuth (Google / Яндекс / VK / Apple / Telegram), синхронизация состояния, рейтинг. Хранилище — KV-неймспейс `IRONTRACK` (`cloud/wrangler.toml`). Секреты в репозиторий не попадают — только в Cloudflare Pages.
- Секреты Cloudflare Pages: `TELEGRAM_BOT_TOKEN`, `TELEGRAM_BOT_USERNAME` (без `@`), а также пары ключей других провайдеров.

### Вход через Telegram

1. В Telegram у **@BotFather** для бота должна быть привязана площадка: `/setdomain` → `irontrack-bq1.pages.dev`.
2. На экране входа появляется кнопка Telegram (Login Widget, `https://telegram.org/js/telegram-widget.js`).
3. После входа виджет отдаёт подписанный профиль в `POST /api/oauth/telegram`, бэкенд проверяет HMAC-SHA256 по токену бота и выдаёт сессионный токен.

## Liquid glass-переходы

Переходы между разделами сделаны на View Transitions API: `.rail`, `.topbar`, `.dock` и блик `.lg-sheen` получают `view-transition-name` и остаются на месте, контент уезжает с blur/scale/opacity по направлению (`fwd` / `back`), поверх проходит стеклянный блик, а «жидкая» пилюля `.nav-pill` переезжает к активному пункту. В браузерах без View Transitions работает CSS-fallback, при `prefers-reduced-motion` анимации отключаются.

## Дизайн (v4)

- **Пять скинов** в «Профиль → Система»: `Электрик` (тёмно-синий + электрик-блю и капля оранжевого), `Небо` (небесно-голубой с белым и ярко-розовым), `Полночь` (глубокий синий с белым и светло-розовым), `Фарфор` (светлый, глубокий синий + фуксия), `Пульс` (неоновый бирюзово-розовый). Скин применяется и к экрану входа.
- **Типографика:** Unbounded (заголовки, метрики) + Manrope (текст); шрифты вшиты в `index.html` (base64, без внешних запросов).
- **Иконки:** спрайт Lucide (51 символ, `<symbol id="i-*">`) вместо эмодзи.
- **Магнитные кнопки:** тянутся за пальцем/курсором (сдвиг, растяжение, лёгкий наклон), при нажатии становятся чуть больше, белое «мягкое пятно» следует за пальцем, возврат на пружине (`linear()`), обводка 0.5px.
- **Анимации:** курсор-орб, ClickSpark, aurora-фон, 3D-tilt карточек, SplitText заголовков, spotlight-подсветка, счётчики и stagger-появление; при `prefers-reduced-motion` отключаются.
- **Иконка приложения и PWA:** тёмно-синий фон, электрик-синяя гантель с одной горячей оранжевой пластиной и орбитальным кольцом.
