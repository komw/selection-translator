# Selection Translator — macOS

A native Swift/AppKit menu-bar translator. Use an OpenAI **Chat Completions**-compatible API
on macOS 13+, or a local MLX model on Apple Silicon with macOS 14+ and the native helper.
The app does not bundle model weights. See [Local MLX setup](#local-mlx-apple-silicon-macos-14)
and the [implementation plan and validation status](docs/LOCAL_MODELS_PLAN.md).

## Ready-to-use app

After building: **`dist/Selection Translator.app`**.

1. Copy the application to `/Applications` and launch it from that location.
2. The default shortcut is now **Command + backslash** (`⌘\`).
3. Click the menu-bar icon → **Settings…**.
4. Choose your engine. In API mode, enter the full URL, the model name and the
   optional key in **API**. For offline inference, see [Local MLX setup](#local-mlx-apple-silicon-macos-14).
   You choose the result language in **Tłumacz i wklej → Język i skrót** (Translate & paste → Language and shortcut)
   or **Tłumacz do okna → Język i skrót** (Translate to window → Language and shortcut) — not in the connection settings.
   The default URL is `http://127.0.0.1:12382/v1/chat/completions`, the model is `small`.
5. Grant the app the **System Settings → Privacy & Security → Accessibility**
   permission. Buttons leading to these settings are also available in the app.
6. Go back to your editor/Slack, select text and press the configured shortcut
   (default `⌘\`).

In the replace action, do not change the selection or the active app while the request
is running. If we detect a change of the active app, of the available AX selection, or of
the clipboard, the pasting is cancelled. Not all editors expose the selection
via Accessibility — in that case the active app and the clipboard generation are checked.
After translating, the clipboard is restored only if the user has not copied
something new. The status/error message is available in the menu and in the
icon tooltip.

## Two independent actions (since 0.4.0)

Since 0.4.1, the default read shortcut is `⌘'`. The older factory `⌥⌘\` is
migrated automatically, preserving the language and prompts. Custom combinations
are not changed; the migration does not create a conflict with your custom replace
shortcut. A repeated, deliberate choice of the old combination in the new version
remains saved.

| Action | Default shortcut | Default language | Result |
|---|---|---|---|
| Translate & paste (`Tłumacz i wklej`) | `⌘\` | English | Pasted in the original editor |
| Translate to window (`Tłumacz do okna`) | `⌘'` (Command + apostrophe) | Polish | Stays in a separate window |

Since 0.5.0 both actions have peer settings sections: **Tłumacz i wklej** (Translate
& paste) and **Tłumacz do okna** (Translate to window). Each has its own tabs
**Język i skrót** (Language and shortcut), **Prompt tekstu** (Text prompt), **Prompt
formatu** (Formatting prompt). Reading additionally has its own enable toggle.
Languages, prompts and shortcuts are independent; the API/model and the key
remain shared.

Example: the main action translates PL→EN and replaces the message, while the
read shortcut shows ENG→PL without changing the message. The source language is
recognized by the model.

### The read window

- Shows progress and, after finishing, **stays open**. This is a separate window,
  not the inactive HUD of the replace action. It also works when the optional
  HUD is turned off.
- After the selection is copied, the clipboard is restored immediately. We do not
  send Cmd+V and do not automatically publish the translated text to the
  clipboard.
- Losing the window focus / switching apps / closing ends the read. While
  generating, it also cancels the request. A late result cannot reopen the window.
- The HTML result preserves, among other things, bold, italics, lists, links, code
  and text styles. Slack Delta is converted to HTML locally; consecutive code
  lines are grouped, and indentation and alignment are carried over. This is
  text formatting, not a guarantee of identical pixels or of handling every
  unusual application embedding.
- Since 0.4.2 the content has a graphite background matching the window, light
  text and a compact base of about 13 px. The area under the WebKit page is also
  dark, so it does not flash white. Colors/backgrounds and font sizes from the
  source copy are adjusted to the theme (including `!important` declarations),
  but bold, italics, headings, lists and code remain.
- The result can be selected/copied in the view. **Kopiuj tekst** (Copy text) is a
  manual, explicit action copying the whole valid result as text. Only this user
  choice changes the clipboard; it does not paste into the editor.
- WebKit renders in a separate process, without Auto Layout in our window. If the
  renderer is unavailable, the window clearly switches to the shortened text
  preview; manual Copy text still covers the whole result.

Before display, the HTML passes through the native Sanitizer API, if available,
or the local fallback **DOMPurify 3.5.0** (Safari/WebKit does not have this API
yet). We transfer the cleaned DOM nodes without re-parsing `innerHTML`. The
renderer's host code runs in the isolated world WKContentWorld.defaultClient;
CSP blocks page scripts, network, frames, forms and objects. External
images/fonts are not fetched, navigation is blocked, and the WebKit store is
non-persistent. The library and its license live in Resources/ReadingView and
are signed with the .app.

### Shortcuts of both actions

Each registration has its own Carbon identifier space, so one action's callback
does not intercept the other. The shortcuts must be different. While recording,
both remain reserved, but they are routed to the active recorder instead of
triggering a translation. Saving is transactional: a conflict or a Keychain
error leaves the previous bindings and settings intact.

When directly swapping two existing shortcuts, Carbon may report a conflict
with the still-reserved old binding. In that case, first save one action under
a third free combination, then set the target shortcuts.

## Settings and prompts

- **Tłumacz i wklej** (Translate & paste): target language, shortcut, both prompts
  and the toggle for the transient center-screen preview. The result replaces the
  selection only after full validation.
- **Tłumacz do okna** (Translate to window): action enable, a separate target
  language, shortcut and both prompts; the result only in the window, with no
  automatic pasting.
- **Engine:** choose OpenAI / OpenAI-compatible API or Local MLX for both actions.
  With Local MLX selected, formatted selections (Slack/HTML) are translated as
  plain text: the structured segments protocol — and with it structure-preserving
  pastes — is an API-engine capability, while small local models produce
  unstructured text reliably. The Engine tab also sets **auto-unload**: seconds
  of inactivity after which the local model's memory is released (default 60 s,
  0 keeps it loaded); the next translation reloads it from disk.
- **API:** the full `/v1/chat/completions` endpoint, the API model and the API key.
- **Local models:** inspect, download and select a model snapshot from Hugging Face.
- **Wygląd** (Appearance): skin choice with a preview. Saving applies to both
  window kinds and to the settings.
- **General:** shared response streaming, translating sentences in code, starting
  with the system, Accessibility and logging.
- In both actions, **Język i skrót** (Language and shortcut) sets the **result**
  language, not the source. The source language is recognized automatically by
  the model.
- **Prompt tekstu** (Text prompt) and **Prompt formatu** (Formatting prompt) inside
  each action edit its own full system prompts. Resetting one does not change
  the other.
- `{target_language}` is replaced with the language from the settings.
- Each prompt has its own button to restore the default value.
- **Zapisz** (Save) commits the changes; **Anuluj** (Cancel) or closing the window
  discards them.
- The formatting prompt must preserve the response contract:

```json
{"segments":[{"id":1,"text":"Translated text"}]}
```

Do not change the identifiers, the number of segments or their boundaries. An
incomplete response is not pasted. Formatting, native Slack mentions and line
breaks are assembled by the application, not by the model.

The option to translate text inside code formatting is on by default. Ordinary
sentences in `code`/`code-block` are sent to the model; protecting real code
then relies on the instruction in the prompt. Disabling the option skips whole
code regions.

### Four skins (0.5.0)

In **Settings → Appearance** choose **Graphite**, **Midnight blue**, **Forest
green** or **Plum**.
Graphite is neutral grayscale, including its accent. Midnight blue, Forest green
and Plum use blue, green and purple tones respectively. Each has one shared palette
for AppKit and HTML: it covers the preview cards and icon, the reading window,
links, code and selection. The compact read text (~13 px) and the semantic
formatting do not change.

Changing the choice immediately shows a preview in the settings, but does not
modify the saved configuration. **Zapisz** (Save) applies the theme to subsequent
translations; **Anuluj** (Cancel) and closing discard the draft. The form is not
rebuilt, so switching skins does not lose edited prompts or connection fields.
An older configuration without a skin keeps all its settings and gets Grafit
(Graphite); unknown skin identifiers also safely fall back to Grafit without
resetting profiles.

## Starting with the system

The app can start automatically when you log in. Toggle **Start automatically
when you log in** in **Settings → General**, or from the menu-bar menu
(**Start at login: on / off**). The app registers itself as a macOS login item
(ServiceManagement `SMAppService.mainApp`); you can also manage it in
System Settings → Login Items & Extensions.

Two notes:

- The login item is bound to the app bundle's code signature. After replacing
  an ad-hoc-signed `.app` file, the item may stop launching the app — re-enable
  it from the menu or System Settings.
- Keeping the app in a stable location such as `/Applications` makes the login
  item most reliable.

## Changing a shortcut

In **Settings → Translate & paste / Translate to window → Language and shortcut**
click the button with the current combination and press a new one, e.g. **Control + Shift +
T**. Escape cancels the recording; Tab ends it and moves focus on. Changes take
effect only after **Save**, without a restart. Cancelling/closing the
settings does not change the saved shortcut.

Recording uses a local event monitor of the active window, ahead of menu shortcut
handling — it does not depend on the button keeping focus. It ends after a click
outside the recorder, loss of window/app activity, Escape, Tab or closing the
window. The current shortcut **remains reserved in the system**: while recording
it is routed to the recorder instead of triggering a translation. This also
makes it possible to re-record the same combination without the risk of losing
its registration. If another program intercepts the combination, disable the
conflicting shortcut there. We do not use a global raw keyboard monitor or the
extra Input Monitoring permission.

On save, the new shortcut is reserved first. Only after the settings are saved
correctly is the previous one released. A conflict or a Keychain error does not
remove the old registration or save a non-working combination. Ending the
recording neither releases nor re-registers the old shortcut.
Standard combinations the application needs (e.g. Cmd+C/V) are not allowed.

The physical key code and the modifiers are saved, and the label matches the
keyboard layout at the moment of recording. After changing the layout you can
re-record the shortcut. Older settings without a shortcut field keep their API,
prompts and language. Version 0.3 changes the former factory Option + ; to `⌘\`,
but does not change other custom combinations. If you pick Option + ; again in
the new version and save the settings, subsequent launches will keep that
deliberate choice.

## When the shortcut does not respond

1. In the menu, check **Skrót: aktywny / brak rejestracji** (Shortcut: active / no
   registration) and, separately, **Dostępność** (Accessibility). Shortcut
   registration and the Cmd+C/V consent are two different things.
2. If Accessibility shows **BRAK** (NONE), after an ad-hoc update remove the old
   entry from System Settings → Privacy & Security → Accessibility and add the
   current `.app` file from its target location. The application does not change
   these consents automatically.
3. If registration is missing, use **Ponów rejestrację skrótu** (Re-register
   shortcut) or choose another combination. The error shows the OSStatus;
   Command + backslash may be taken by another program. Try, for example,
   Control + Shift + T.
4. Test the shortcut with the menu and the settings closed, in an editor with
   selected text.
5. **Diagnostyka skrótu… → Kopiuj diagnostykę** (Shortcut diagnostics… → Copy
   diagnostics) copies the version, the location of the running application and
   the actual state of the permission/registration. This also lets you detect
   that an old copy of the app is running.

The always-active local technical log:
`~/Library/Logs/SelectionTranslator/shortcuts.log` (permissions `600`, rotated).
It contains only the registration cycle, identifiers, key codes/modifiers,
OSStatus, the application version/path and the Accessibility state. **It does not
contain the selection, typed text, prompts, the API address or keys.** The
`key_received` entry confirms that an event arrived from the system;
`translation_shortcut` shows the permission state at the moment of the action.

## Preview and streaming

Both options are independent and on by default:
**Tłumacz i wklej → Język i skrót** (Translate & paste → Language and shortcut)
controls the transient preview, and **Ogólne** (General) — the streaming shared
by both actions.

- **Podgląd na środku ekranu** (Center-screen preview): the source on top, the
  translation below. The window is inactive, does not take focus or clicks and
  appears on the screen with the mouse pointer. It disappears after the complete
  result is received and validated, before pasting, and also on error or
  cancellation. After hiding, the fields are cleared. The preview is explicitly
  a shortened fragment: up to 1500 characters from the start of the source and
  the last 2400 characters of the translation. The full text is still translated
  and pasted.
- **Streaming SSE:** the request contains `stream=true`, and the text grows in
  the preview while generating. For formatted text, the partial JSON is locally
  transformed into readable text with mentions and line breaks. Partial results
  are never pasted into the editor; full validation still applies.

If the server does not support streaming, turn it off. Then the `stream`
parameter is not sent, the window shows the source and the wait for the complete
response, and the ready result is pasted immediately. If the server ignores
`stream=true` and returns plain JSON, we handle it without re-issuing the
request. SSE errors do not trigger an automatic second request. An interrupted
stream or the response length limit does not end with pasting truncated text.

Note: the preview shows the selection on the screen. Turn it off for
confidential content or while sharing your screen. Logging the translation
content is a separate option and remains off by default.

### Preview appearance

The panel and the sample in **Appearance** use the same palette and card
styling. The panel and both card fills are opaque, so the colors do not depend
on the app or wallpaper behind them. The solid accent color marks the translation
card, icon and live indicator. The **GENERATING** and
**LIVE** labels communicate progress without a percentage estimate.

The system's **Increase Contrast** setting strengthens the outlines and
secondary labels without changing the card fills. The rounded corners, native
shadow and manual layout do not require blur effects or animation.

## Cancellation and runtime diagnostics

Since version 0.3.2, the preview is a simple panel with manually set frames,
without NSTextView, scrolling or Auto Layout. Window construction does not
happen inside a synchronous `@Published` emission: updates are deferred to the
next UI run-loop turn and coalesced, and the final hide replaces pending stale
fragments.

**Anuluj tłumaczenie** (Cancel translation) immediately hides the preview,
releases the busy state and restores the clipboard, as long as the application
is still its owner. The request is cancelled, but even if the transport does not
react immediately, its late response cannot paste anything, alter the new task
or show the window again. An independent 90-second limit unblocks the
application even if the request never ends. Cancellation is not offered during
the short copying phase or after pasting has started.

**Otwórz log działania** (Open runtime log) now leads to the always-active file:
`~/Library/Logs/SelectionTranslator/runtime.log` (permissions `600`, rotated).
Its writing is performed off the UI thread. It contains task identifiers and
stages, durations, byte/segment counts, option states, HTTP/error codes, the
entry/exit of panel creation, label setting and window showing,
completion/cancellation and clipboard cleanup. It does not save text, prompts,
API keys or request/response content.

For the next issue, the tail of `runtime.log` is enough: for example,
`preview_create_begin` without `preview_create_done` narrows the problem to UI
construction, and `http_headers` / `api_done` show whether the API has already
responded. `preview_order_front_done` contains the system window visibility
state but does not guarantee that the window is not covered on the desktop.

The optional, sensitive **log of translation content** remains separate in
`debug.log`, and the technical key journal in `shortcuts.log`. The content log
still requires enabling the diagnostics option. We do not automatically re-run
cancelled requests.

## Readable API errors

Since version 0.3.5, an unavailable server (e.g. `NSURLErrorDomain -1004`), a
network loss, a TLS problem or a timeout produce the window
**API OpenAI jest niedostępne** (OpenAI API is unavailable). This also applies to
configured local OpenAI-compatible servers. The alert contains an explanation,
the code and the buttons **Zamknij** (Close), **Ustawienia API…** (API settings…)
and **Otwórz log** (Open log).

HTTP 401/403 shows an access/key error, 404 — an endpoint/model error, 429 — a
limit, and 5xx — server unavailability. We do not display or log the raw server
response or URLs containing queries/keys. Cancellation does not open the error
alert.

The window is independent of the optional translation HUD. It appears only
after the clipboard is restored and the busy state is cleared; the UI is
scheduled on the next main queue turn. Nested alerts are not opened for multiple
errors.

In `runtime.log`: `http_failed` contains the category and the network/HTTP code,
`api_error` classifies the failure, and `api_error_ready` / `api_error_presented`
/ `api_error_dismissed` let you trace the window. Missing macOS Accessibility
produces a separate window **Brak uprawnienia Dostępność** (Accessibility
permission missing) with the button **Nadaj Dostępność…** (Grant Accessibility…)
and the events `accessibility_denied` / `permission_error_*`. It is not
disguised as API unavailability — in that situation the request is not sent at
all.

## The beginning of plain text

Since version 0.3.4, the plain text path (without HTML/RTF/Slack Delta)
reproduces exactly the initial whitespace of the original selection. Extra blank
lines, spaces or tabs from the model are not prepended to the result. Deliberate
blank lines and indentation selected by the user remain preserved. The same rule
applies to the streaming preview and the final paste.

We do not trim the end of the response, paragraphs or indentation inside the
text. Rich text does not go through this normalization. In the runtime log, the
`plain_prefix_normalized` entry confirms the prefix change without revealing the
content.

## Formatting and security

- Read priority: native `slack/texty` in the Chromium clipboard → HTML → RTF →
  text.
- Slack's native Delta preserves attributes, mention identifiers, lists, code and
  embedded objects. Embedded objects and marked mentions are not translated.
- The Slack result contains the native format, HTML and plain text. The HTML is
  also the formatted representation for other applications. The HTML fallback for
  unusual Slack attributes/embeddings is simplified; the native Delta remains
  complete.
- HTML is parsed locally. Tags and attributes do not reach the model; the
  replaced text is escaped. We do not use the AppKit HTML importer and do not
  fetch document resources. Input RTF is converted by AppKit.
- The API key goes only to the Keychain and to the header of the chosen API, not
  to UserDefaults. The remaining settings are in the application's UserDefaults.
- A remote API requires HTTPS. HTTP is allowed only for `localhost`, IPv4
  loopback `127.x.x.x` and IPv6 `::1`. Redirects are blocked so that the key and
  the selected text are not passed on.
- In API mode, text is sent to the server designated by the user. In Local MLX
  mode, text stays on the Mac. The app contains no telemetry or ready-made credentials.
- API translation content diagnostics is off by default. Once enabled, the log
  contains the selection, mentions and the model's responses. The file has
  permissions `600` and is rotated: `~/Library/Logs/SelectionTranslator/debug.log`.

## Local MLX (Apple Silicon, macOS 14+)

The local engine requires a build with the native helper (see below). In **Settings →
Local models**, check `mlx-community/gemma-4-e2b-it-4bit` or another supported
public `owner/repository`. Review the revision, size and model terms, then click
**Download Model**. This example needs about 3.58 GB of disk space; that is not
its RAM requirement. The conversion and upstream Gemma 4 model cards declare
different license metadata; consult both links shown in settings before downloading.

After verification, click **Use Selected Model**, choose **Local MLX** in
**Engine**, and **Save**. Both translation shortcuts then use the model on your
Mac. The app sends no local selection to Hugging Face or to the API, does not
fall back to the API, and does not log local translation content. Hugging Face
is contacted only to inspect or download models. Existing API settings stay intact.

Downloads are pinned to a repository revision and stored in
`~/Library/Application Support/SelectionTranslator/Models`. Interrupted transfers
can be retried; already verified files are reused. Only public, ungated, compatible
safetensors repositories are supported. The helper loads one model and releases
it after two minutes of inactivity, or via **Unload Local Model**. Cancel a
translation to stop the helper immediately. Use a shorter selection if the
model exceeds its context or output limits.

## Building

The API-only build needs Xcode tooling with Swift 5.9+ (verified with the Swift
6.4 compiler in Swift 5 language mode) and requires no external Swift packages.
The HTML renderer includes a pinned copy of DOMPurify 3.5.0 and its license.

```sh
./build.sh             # API-only, architecture of the current computer
./build.sh --universal # API-only, Apple Silicon + Intel
./test.sh              # local tests, no GUI and no real clipboard
./clean.sh             # remove dist/ + ModelHelper/.build (--dist/--helper/--global,
                       # --dry-run, -y); never touches models, settings or Keychain

# One-stop on Apple Silicon: tests, MLX helper, universal app, self-check,
# and (if present) replacing the copy installed in /Applications:
./build-all.sh

# The explicit equivalent of the local part of the above:
# From Terminal.app on Apple Silicon, with full Xcode (Swift 6.3+):
./build.sh --universal --with-local-models --self-check
```

The default scripts invoke `xcrun swiftc` directly, then package and sign the
`.app`. The opt-in local build resolves and builds the pinned Swift/MLX helper
with `swift build` (`build-helper.sh`; the xcodebuild CLI cannot materialize a
scheme for MLX's nested C/Metal target). The helper build first checks the
`metal` compiler: Xcode 26.x keeps it in a separate Metal Toolchain component,
which the script downloads when missing; if that Xcode build does not accept
the component, the script transparently switches the helper build to the
Command Line Tools toolchain, whose metal is self-contained. `--self-check`
exercises Metal in the signed helper; no build command downloads model
weights. Intel runs the API engine only, even in a Universal build.
`build-all.sh` does the same, plus the self tests and the /Applications
install, in one command. In environments that do not restrict SwiftPM, `swift
build` and `swift run TranslatorSelfTests` also work for the parent app and
tests.

`ARCH=x86_64 ./build.sh` allows building the Intel variant. Run the tests on the
native architecture. The tests use stubs for the keyboard, the clipboard, the
Keychain and HTTP; they do not send real requests and do not ask for
Accessibility. The interface, the permissions and real Cmd+C/V require manual
verification after launching the `.app`.

### Signing and distribution

The default signature is **ad-hoc**, for local use — this is not a notarized
release. Standard distribution to other users requires a Developer ID, Apple
notarization and, preferably, a stable signing identity:

```sh
CODE_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' ./build.sh --universal
```

This variant enables the hardened runtime and a timestamp; notarization is done
separately. Rebuilding an ad-hoc-signed application may require re-granting
Accessibility or re-consenting to read the Keychain. Move the application to its
target location first, and only then grant it the permissions.

## Project layout

- `Sources/TranslatorCore` — configuration, prompts, HTTP, validation, HTML and
  Slack Delta.
- `Sources/TranslatorMac` — clipboard, global shortcut, Accessibility, Keychain,
  logging, the transaction coordinator, the HF model catalog and helper IPC.
- `ModelHelper` — the pinned arm64 MLX inference helper and tokenizer adapter.
- `Sources/SelectionTranslator` — the icon/menu and the native AppKit settings
  window.
- `Tests/TranslatorSelfTests` — tests for the codecs, formatting, API, settings
  and transactions.
- `Packaging/Info.plist` — menu-bar app metadata, without a Dock icon.
