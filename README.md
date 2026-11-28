# SaveIt

Share any public post link to SaveIt and the HD video or photo lands in your Photos. Carousels save every item.

**Bundle ID:** `com.bobbymedia.saveit` (+ share extension `com.bobbymedia.saveit.share`) · iOS 16+ · unsigned IPA for Sideloadly / AltStore.

## How to use

1. In TikTok, Instagram, X, Reddit, Pinterest, Facebook… tap **Share › More › SaveIt** (first time: turn SaveIt on under *Edit Actions*).
2. The link is looked up (a few seconds), the sheet **closes by itself** about a second after the download starts, and the file finishes in the background. You get a notification (with a thumbnail) when it's in Photos, or when it failed (tap *Retry*).
3. Or copy a link, open SaveIt and tap **Paste**. Everything you add goes in a **persistent queue**; failures retry automatically (10 s, 45 s, 3 min) and can be retried by hand.

### What runs where (honest version)

A free Apple ID can't use App Groups, so the share extension and the app can't share files or a queue. That decides how background works:

| Case | What happens | Needs the app opened? |
| --- | --- | --- |
| Share a post/reel/tweet/pin/photo from the share sheet | Extension looks it up, starts the download, closes the sheet in ≤ 6 s, keeps running ~30 s of iOS-granted background time, saves to Photos, notifies. | No, if it finishes in that window (most clips). |
| Same, but the download outlasts iOS's grant | Extension cancels, posts **"Tap to finish saving"**. Tapping puts the link in the app's queue. | Yes (one tap, from the notification) |
| Long YouTube videos, Instagram stories (need your sign-in), "Always open the app" | Handed to the app (`saveit://dl?url=…`); the app starts its **background URLSession** and you can switch away. | App flashes open once |
| **Shortcut "Save link with SaveIt"** (set up once, *Show in Share Sheet*) | Runs inside the app **without opening it**, straight into the durable queue / background session. Survives the app being suspended or killed. | No |
| Link added inside the app | Durable queue + background session; iOS relaunches the app in the background to save to Photos when downloads finish. | No |

Background pieces: one background `URLSession` (`handleEventsForBackgroundURLSession` finishes and saves jobs with no UI), the queue in a JSON file, `beginBackgroundTask` around lookups/merges/saves, a `BGProcessingTask` that resumes the queue, local notifications.

## Stories (v1.1)

Open the **Stories** tab, pick a platform, type a username, then **Save all** or tick the ones you want. Highlights open in a sheet. Saves go through the same queue to Photos. Story links work too (`instagram.com/stories/<user>/<id>`, `snapchat.com/add/<user>`, `tiktok.com/@user/story`).

| Platform | How | Status |
| --- | --- | --- |
| Snapchat | public profile page, no sign-in (stories, Spotlight-style snaps and highlights) | verified live |
| Instagram | Instagram no longer shows stories to anonymous visitors; **Sign in to Instagram** (in-app web view, your own account). Cookies live only in this iPhone's Keychain and are used only to load what you can already see. Highlights too. | needs sign-in |
| TikTok | tikwm story endpoint, no sign-in | endpoint responds; only works when the account has a story up |
| Facebook | no public method | not supported |

Private accounts only work if you follow them with the signed-in account. Stories vanish after 24 h. Instagram may rate-limit or ask you to confirm a login; go easy on bulk loading.

## How links are resolved (free, no API keys)

Tried in order, first that works wins; if the file it returns won't download, the next one is tried:

| Site | Order |
| --- | --- |
| TikTok (videos + photo slideshows) | tikwm.com API → cobalt → web page |
| X / Twitter | api.fxtwitter.com → api.vxtwitter.com → cobalt |
| Instagram (posts, reels, carousels) | instagram.com/p/…/embed → cobalt → web page / WKWebView |
| Reddit | reddit .json (video + DASH audio merged, galleries) → cobalt → web |
| YouTube / Shorts | cobalt → YouTube InnerTube (on-device; HD video + audio merged with AVFoundation) |
| Vimeo | cobalt → player config → web |
| Facebook, Pinterest, Snapchat, Bluesky, Streamable, others | cobalt → og:video / page JSON → WKWebView render |
| Direct .mp4 / .jpg / … links | downloaded as-is |

Your own [cobalt](https://github.com/imputnet/cobalt) server (Settings › Your own server) is always tried first.
Public no-key cobalt servers are volunteer-run and can go down; add others in Settings or tap *Find more public servers*.

## Build

GitHub Actions (`.github/workflows/build-ipa.yml`, macos-15): `swift test` → XcodeGen → `xcodebuild archive CODE_SIGNING_ALLOWED=NO` → `SaveIt.ipa` artifact.

`swift run saveit-probe <links…>` runs the same resolver from a Mac/Linux shell as a smoke test.

## Not supported

Private or login-only posts, Facebook stories, private-account stories you don't follow, DRM-protected or paid content (Netflix, Disney+, paid courses, etc.).
