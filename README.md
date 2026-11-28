# SaveIt

Share any public post link to SaveIt and the HD video or photo lands in your Photos. Carousels save every item.

**Bundle ID:** `com.bobbymedia.saveit` (+ share extension `com.bobbymedia.saveit.share`) · iOS 16+ · unsigned IPA for Sideloadly / AltStore.

## How to use

1. In TikTok, Instagram, X, YouTube, Facebook, Reddit, Pinterest… tap **Share › More › SaveIt** (first time: turn SaveIt on under *Edit Actions*).
2. It downloads and saves to Photos inside the share sheet. Long YouTube videos open the app to finish (`saveit://dl?url=…`).
3. Or copy a link, open SaveIt and tap **Paste** (or the *Link copied* banner).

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
