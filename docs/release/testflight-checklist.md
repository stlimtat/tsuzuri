# TestFlight release: Lead checklist

The **Release (TestFlight)** workflow ([`.github/workflows/release.yml`](../../.github/workflows/release.yml)) archives the iOS app, signs it and uploads it to App Store Connect. It runs only when started by hand on `main` (Actions → Release (TestFlight) → Run workflow).

Each upload gets:

- **Build number** = the workflow run number (`CURRENT_PROJECT_VERSION`).
- **Commit** = the full commit SHA, in `Info.plist` as `TsuzuriCommit` (from the `TSUZURI_COMMIT` build setting). The workflow fails before uploading if the archived app's `Info.plist` lacks it ([`scripts/verify-archive.sh`](../../scripts/verify-archive.sh)).

The Library's **About Tsuzuri** sheet (the ⓘ button) shows both, e.g. `Build 42 · 0123abc`. Local and unsigned CI builds show `Build 1 · dev`.

The steps below are one-time and only the Lead can do them. Do them in order.

## 1. Apple Developer Program

- [ ] Enrol in the [Apple Developer Program](https://developer.apple.com/programs/enroll/) (paid, yearly). Note your **Team ID** (Membership details); the workflow reads it from the provisioning profile, so it is not a secret.

## 2. Bundle ID and iCloud container

In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list):

- [ ] Register the iCloud container **`iCloud.net.stlim.tsuzuri`** (Identifiers → iCloud Containers).
- [ ] Register the App ID **`net.stlim.tsuzuri`** (explicit, not wildcard). This must match the `TSUZURI_BUNDLE_ID` build setting in `Apps/iOS/Tsuzuri.xcodeproj`.
- [ ] Enable the **iCloud** capability on it, with CloudKit, and assign the container `iCloud.net.stlim.tsuzuri`.

## 3. App Store Connect app record

- [ ] In [App Store Connect](https://appstoreconnect.apple.com/apps) → Apps → **+** → New App: platform iOS, name Tsuzuri, primary language English, bundle ID `net.stlim.tsuzuri`, any SKU (e.g. `tsuzuri`).

## 4. Apple Distribution certificate (.p12)

- [ ] On your Mac, Keychain Access → Certificate Assistant → Request a Certificate From a Certificate Authority (saved to disk).
- [ ] Certificates → **+** → **Apple Distribution**, upload the request, download and double-click the `.cer`.
- [ ] In Keychain Access → My Certificates, right-click **Apple Distribution: …** → Export as `distribution.p12` with a strong password (keep the password in 1Password).

## 5. App Store provisioning profile

- [ ] Profiles → **+** → Distribution → **App Store Connect**, App ID `net.stlim.tsuzuri`, the Apple Distribution certificate from step 4. Name it e.g. `Tsuzuri App Store`. Download `Tsuzuri_App_Store.mobileprovision`.
- [ ] If you later add a capability or renew the certificate, regenerate the profile and update its secret (step 8).

## 6. App Store Connect API key

- [ ] App Store Connect → Users and Access → Integrations → **App Store Connect API** → Team Keys → **+**, name `Tsuzuri CI`, access **App Manager**.
- [ ] Download `AuthKey_<KEY ID>.p8` (only downloadable once). Note the **Key ID** and the **Issuer ID** shown above the key list.

## 7. CloudKit production schema

The app syncs through one custom zone, **`Library`**, in the **private** database of `iCloud.net.stlim.tsuzuri`. CloudKit creates record types and fields in the **development** environment the first time a development build saves them. TestFlight builds use the **production** environment, which starts empty and never creates schema on its own (ADR 0007: deploy the schema before a TestFlight build ships).

Which environment a build uses is the `com.apple.developer.icloud-container-environment` entitlement, set from the `TSUZURI_ICLOUD_ENVIRONMENT` build setting: `Development` for Debug, `Production` for Release (the archive). Exporting for App Store Connect also sets it to `Production`.

The schema the app needs:

| Record type | Field | Type | Set when |
|---|---|---|---|
| `Work` (record name = the Work ID) | `schemaVersion` | Int(64) | a Work is saved |
| | `updatedAt` | Date/Time | a Work is saved |
| | `payload` | Asset (the Work's `ComicSchema` JSON) | a Work is saved |
| | `deletedAt` | Date/Time | a Work is deleted (its tombstone) |

No indexes are needed: the app reads the zone's change feed, never queries, so `recordName` does not need to be queryable. Page files are in iCloud Drive, not CloudKit, and need no schema.

- [ ] Run a **Debug** build from Xcode, signed with your team, on a device or simulator signed in to your iCloud. Add a sample Work (**+** → **Add Sample Work**), rename it, then **delete** one (the delete creates `deletedAt`). The sync indicator at the bottom of the Library should read `Synced`.
- [ ] [CloudKit Console](https://icloud.developer.apple.com/) → `iCloud.net.stlim.tsuzuri` → Development → Schema: check record type `Work` has the four fields above.
- [ ] Schema → **Deploy Schema Changes…** to production.
- [ ] Repeat whenever the record schema changes, before shipping the build that needs it. (A `ComicSchema` version change alone doesn't: the JSON is inside `payload`.)

If a TestFlight build's sync indicator reads `Sync error` and tapping it shows a message about an unknown record type or field, the production schema is missing something: deploy it as above.

## 8. GitHub secrets

The workflow reads exactly these six repository secrets (Settings → Secrets and variables → Actions). Your `gh` runs through the 1Password plugin, so set each with `op plugin run -- gh secret set NAME < file`. Binary files are stored base64-encoded. Run from the folder holding the downloaded files, then delete the intermediate files.

| Secret | Contents |
|---|---|
| `APPLE_DISTRIBUTION_CERTIFICATE_P12_BASE64` | `distribution.p12` (step 4), base64 |
| `APPLE_DISTRIBUTION_CERTIFICATE_PASSWORD` | the `.p12` export password |
| `APP_STORE_PROVISIONING_PROFILE_BASE64` | the `.mobileprovision` (step 5), base64 |
| `APP_STORE_CONNECT_API_KEY_P8` | `AuthKey_<KEY ID>.p8` (step 6), as is (text) |
| `APP_STORE_CONNECT_API_KEY_ID` | the Key ID, e.g. `ABC123DEFG` |
| `APP_STORE_CONNECT_API_ISSUER_ID` | the Issuer ID (a UUID) |

```bash
base64 -i distribution.p12 -o distribution.p12.b64
base64 -i Tsuzuri_App_Store.mobileprovision -o profile.b64
op plugin run -- gh secret set APPLE_DISTRIBUTION_CERTIFICATE_P12_BASE64 --repo stlimtat/tsuzuri < distribution.p12.b64
op plugin run -- gh secret set APP_STORE_PROVISIONING_PROFILE_BASE64 --repo stlimtat/tsuzuri < profile.b64
op plugin run -- gh secret set APP_STORE_CONNECT_API_KEY_P8 --repo stlimtat/tsuzuri < AuthKey_ABC123DEFG.p8

# Values without a file: gh prompts for them when stdin is a terminal (nothing lands in shell history).
op plugin run -- gh secret set APPLE_DISTRIBUTION_CERTIFICATE_PASSWORD --repo stlimtat/tsuzuri
op plugin run -- gh secret set APP_STORE_CONNECT_API_KEY_ID --repo stlimtat/tsuzuri
op plugin run -- gh secret set APP_STORE_CONNECT_API_ISSUER_ID --repo stlimtat/tsuzuri

rm distribution.p12.b64 profile.b64   # keep the originals in 1Password, not on disk
op plugin run -- gh secret list --repo stlimtat/tsuzuri
```

The secrets exist only in GitHub. During the job they are written to the runner's temp folder and a temporary keychain, and the last step deletes both even when an earlier step fails.

## 9. First upload and internal testing

- [ ] Actions → **Release (TestFlight)** → Run workflow, branch `main`.
- [ ] Wait for App Store Connect to finish processing the build (email, usually 5–30 minutes).
- [ ] App Store Connect → Tsuzuri → TestFlight → Internal Testing → **+** create a group (e.g. `Lead`), add yourself as an internal tester, and add the build. Internal builds need no Beta App Review.
- [ ] Install **TestFlight** on your iPhone, accept the invite, install Tsuzuri.
- [ ] Open it, tap ⓘ and check About Tsuzuri shows `Build <run number> · <first 7 characters of the commit>`.

## Two-device sync test (TestFlight acceptance)

Install the same TestFlight build on an iPhone and an iPad signed in to the **same** Apple Account, with iCloud Drive on. There is no push yet: a device picks up changes from the other when it comes back to the foreground or on pull to refresh, not while it stays open.

**Add Sample Work** is in Debug builds only. A Release (TestFlight) build adds Works only by importing EPUBs, so add the sample Work below from a Debug build signed with your team on the same Apple Account (it syncs through the Development environment, not Production).

- [ ] Both devices: the sync indicator at the bottom of the Library reads `Synced`.
- [ ] iPhone: add a sample Work. Wait for `Synced`.
- [ ] iPad: switch away and back (or pull to refresh). The Work appears as `Sample Work`, `1 Page`, with a plain placeholder: its Page is not downloaded yet.
- [ ] iPad: tap the Work. Its Page downloads from iCloud Drive and shows; after **Done** the placeholder becomes the Page.
- [ ] iPhone: rename the Work (**⋯** → **Rename**). iPad: refresh; the new name shows.
- [ ] iPhone: delete the Work (**⋯** → **Delete**). iPad: refresh; it is gone.
- [ ] iPhone: turn on airplane mode, then pull to refresh. The sync indicator reads `Offline`, and tapping it says iCloud is unavailable. Add, rename and delete Works: nothing is blocked.
- [ ] Turn airplane mode off and pull to refresh (or switch away and back). The indicator goes to `Syncing` then `Synced`, and the iPad shows the changes after its own refresh. Nothing made offline is lost.

Report anything else the sync indicator shows (`Sync error`) with the full message it shows when tapped.

## EPUB import (physical devices)

XCUITest imports bundled fixtures instead of driving these entry points, so check them by hand on an iPhone and an iPad with a few DRM-free EPUBs in Files (for example from Standard Ebooks).

- [ ] **+** → the Files picker shows EPUBs; pick several. A sheet lists each file with its status and the overall count; each book appears in the Library with its name, author and cover.
- [ ] In Files, share an EPUB to Tsuzuri (or long-press → Share → Tsuzuri). The app opens and imports it.
- [ ] iPad: drag several EPUBs from Files (Split View or Slide Over) onto the Library. All of them import.
- [ ] Import a book bought from a store that uses DRM. It is refused with the copy-protection explanation, and nothing is added.
- [ ] Import the same EPUB twice. The Library shows two Works.

## Metadata editor (physical devices)

XCUITest covers the form, undo, Save and a cover from Photos. Check the rest by hand.

- [ ] Edit a book's title, authors and cover on the iPhone and save. After a refresh, the iPad shows them, and its details show every edit.
- [ ] Replace a cover from Files, with a picture that is only in iCloud Drive.
- [ ] Choose a large photo as the cover, then at once choose a small one. The form shows the small one, and keeps showing it.
- [ ] Open the same book's details on both devices. Save an edit on the iPhone. On the iPad, without edits, switch away and back: the form shows the new version. Repeat with an unsaved edit on the iPad: it says the Work changed while being edited, shows the iPhone's version and discards the iPad's unsaved edit.
- [ ] Delete the book on the iPhone while the iPad has unsaved edits open. The iPad says the Work is no longer in the Library, keeps the edits on screen, and Save doesn't claim to have saved them.

## Local builds

This Mac is Intel (x86_64): simulator builds must include x86_64. `scripts/build-app.sh` already builds every simulator architecture (`ONLY_ACTIVE_ARCH=NO`). An unsigned simulator app needs `codesign -f -s - Tsuzuri.app` before `xcrun simctl install`. To regenerate the app icon after changing `docs/assets/logo.svg`, run `scripts/render-app-icon.sh` and commit the PNGs. It also remakes the labelled icons: TestFlight builds show a BETA band (`AppIcon-Beta`, set by the release workflow, which fails the upload if the archive carries another icon), Debug builds show a DEV band (`AppIcon-Dev`), and the Release configuration keeps the clean `AppIcon` for the App Store, so an App Store build is archived and uploaded on its own rather than promoted from TestFlight.
