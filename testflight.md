# Shipping Sinefield to testers with TestFlight

A step-by-step walkthrough, from a clean checkout to friends playing on their
iPhones. Part 1 happens once. Part 2 is what you repeat for every new build.

Names used below:

| Thing        | Value                        |
|--------------|------------------------------|
| Bundle ID    | `com.xsand10s.sinefield`     |
| Team ID      | `7NZCR64534`                 |
| Privacy URL  | `https://xs-and-10s.github.io/sinefield-odin/privacy.html` |
| Version file | `ios/project.yml` (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`) |

How TestFlight is organized:

- **Internal testers** are people on your App Store Connect team (up to 100).
  They get a build as soon as it finishes processing. No review.
- **External testers** are anyone else (up to 10,000). You add them by email
  or with a **public link**. The public link is just another way to invite
  external testers, not a separate kind of tester. The first build you give
  external testers goes through **Beta App Review**. Later builds of the same
  version usually go through faster or skip it.
- A build can be tested for **90 days**, then it expires.
- Testers install Apple's **TestFlight** app from the App Store, then install
  Sinefield from it.

No server of your own is needed. The game talks to SpacetimeDB Maincloud,
which is already running.

---

## Part 1: one-time setup

### 1. Get the repo ready

```sh
cd ~/dev/sinefield-odin
git pull
cd ios && xcodegen generate && cd ..
open ios/Sinefield.xcodeproj
```

In Xcode, choose **Product → Clean Build Folder** (⇧⌘K) once, since the
project changed.

Check **Signing & Capabilities** on the Sinefield target: *Automatically
manage signing* is on, and Team is your paid team (not a Personal Team).

### 2. Publish the privacy policy

On GitHub, open the repo's **Settings → Pages**. Under *Build and
deployment*, choose **Deploy from a branch**, branch `main`, folder `/docs`,
and save. After a minute or two, check that the privacy URL above loads.

### 3. Create the app in App Store Connect

1. Go to [App Store Connect](https://appstoreconnect.apple.com) → **Apps** →
   the **+** button → **New App**.
2. Fill in:
   - **Platforms:** iOS
   - **Name:** Sinefield. This is the store name and must be unique across
     the whole App Store. If it's taken, try something like "Sinefield: Sine
     Racer". The name under the icon on the phone stays "Sinefield".
   - **Primary language:** English (U.S.)
   - **Bundle ID:** pick `com.xsand10s.sinefield`. If it isn't in the list,
     register it at
     [developer.apple.com → Identifiers](https://developer.apple.com/account/resources/identifiers/list)
     (App IDs → App, explicit bundle ID, no capabilities needed), then reload.
     Running the app from Xcode with automatic signing has usually already
     registered it.
   - **SKU:** anything only you will see, such as `sinefield-001`.
   - **User access:** Full Access.
3. Click **Create**.
4. Optional but useful now: in **App Information** (under *General*), set the
   **Category** to Games → Arcade. Under **App Privacy**, enter the privacy
   URL. The App Store needs that later anyway.

### 4. Fill in Test Information

In the app, open the **TestFlight** tab. In the sidebar, under
**Additional**, click **Test Information**:

- **Beta App Description** (required). For example:
  > Steer the sineball through a minefield. Solo runs, a Daily Race against
  > other players' ghosts, and live races for 2 to 6 players.
- **Feedback Email:** where testers' feedback goes. It is also the reply-to
  address on email invitations.
- **Marketing URL:** optional. You can use
  `https://xs-and-10s.github.io/sinefield-odin/`.
- **Privacy Policy URL:** the privacy URL above.
- **Beta App Review Information** (needed for external testing):
  - **Contact:** your name, phone and email. Apple only uses them if the
    reviewer has a question.
  - **Sign-in required:** No.
  - **Review notes**, for example:
    > No account or sign-in. Solo and Daily Race work with one device.
    > Live races (Race → Quick Race) need a second player to start; a
    > single player can still open a lobby and see it wait.

Save.

### 5. Create an internal group

Apple wants an internal group before an external one, and it lets you install
right away while external review is pending.

1. TestFlight tab → sidebar → **Internal Testing → +**.
2. Name it, such as `Me`. Leave **Enable automatic distribution** on so new
   builds reach it without extra clicks.
3. Add yourself as a tester.

### 6. Create an external group

1. TestFlight tab → sidebar → **External Testing → +**.
2. Name it `Friends`.

You add a build and testers to it in Part 2.

---

## Part 2: every build

### 7. Bump the build number

App Store Connect refuses a second upload with the same version and build
number.

```sh
scripts/bump_build.sh          # build + 1, same version
# or, when it's a real new version for testers:
scripts/bump_build.sh 0.2.0    # version 0.2.0, build 1
```

The script edits `ios/project.yml` and re-runs XcodeGen. Commit the change
so the repo matches what you uploaded. (Xcode's upload dialog can also bump
the build number for you, but then the repo falls behind.)

### 8. Archive

1. In Xcode's toolbar, set the run destination to **Any iOS Device (arm64)**.
   Archive is greyed out while a simulator is selected.
2. **Product → Archive.**

Archive builds the **Release** configuration, so Odin builds with
`-o:speed` instead of the debug build you normally run. If something behaves
differently in the TestFlight build, try a Release run from Xcode: Product →
Scheme → Edit Scheme → Run → Build Configuration → Release.

When it finishes, the **Organizer** window opens with the new archive
selected. You can always reopen it from **Window → Organizer**.

### 9. Upload

1. In the Organizer, select the archive and click **Distribute App**.
2. Choose **TestFlight & App Store** and click **Distribute**. Don't pick
   **TestFlight Internal Only**: those builds can never go to external
   testers. (Older Xcode versions call it **App Store Connect → Upload**.
   Choosing **Custom** gives you the step-by-step version, where you can turn
   off "Manage Version and Build Number", since step 7 already did it.)
3. Xcode signs, validates and uploads. Wait for "Uploaded".

Processing on Apple's side takes roughly 5 to 30 minutes. You get an email
when the build is ready, and it appears under the TestFlight tab → **iOS
Builds**.

Because `ITSAppUsesNonExemptEncryption` is already `NO`, you won't be asked
the export compliance question. If a build ever shows **Missing
Compliance**, click it and answer that the app uses no encryption beyond
Apple's built-in HTTPS/TLS.

If the upload is rejected or you get an email that mentions **ITMS-91053**
(missing API declaration), send me the email. It names the binary and API
category to add to the privacy manifest.

### 10. Install it yourself first

If your internal group has automatic distribution on, the build shows up in
the TestFlight app on your iPhone (signed in with your Apple Account) once
processing is done. Install it and play a round of each mode before you send
it to anyone.

### 11. Send it to the external group

1. TestFlight tab → **External Testing → Friends** → **Builds** → **+**, pick
   the build.
2. Fill in **What to Test**, which testers see in the TestFlight app. For
   example:
   > First beta. Try a few solo runs, today's Daily Race, and a live race
   > with another tester (Race → Quick Race, or share a lobby code). Tell me
   > what felt unfair, confusing or too easy.
3. Submit it for review. The status goes to **Waiting for Review**, then
   **Approved**. The first review usually takes about a day.

You can submit up to six builds for review per 24 hours, and only one build
per version can be in review at a time.

### 12. Invite friends

Once the build is **Approved**, open **External Testing → Friends →
Testers**:

- **Public link:** click **Create Public Link**, choose **Open to Anyone**,
  and optionally set a **tester limit** (say 20) so the link can't spread
  far. Copy the link and send it to your friends. You can turn the link off
  or change the limit at any time.
- **Or by email:** click **+ → Add New Testers**, enter names and email
  addresses. They get an invitation email.

What your friends do:

1. Install **TestFlight** from the App Store.
2. Open your link (or the invitation email) on their iPhone and tap
   **Accept**, then **Install**.
3. To send feedback: take a screenshot in the game and share it from the
   TestFlight prompt, or open TestFlight → Sinefield → **Send Beta
   Feedback**. Crashes are reported automatically.

Their feedback and crash reports appear in App Store Connect → TestFlight →
**Feedback** and **Crashes**, and in Xcode's Organizer.

### 13. Later builds

Repeat steps 7 to 9, then add the new build to the Friends group (step 11).
Testers who already joined get it through the TestFlight app; the public link
stays the same.

---

## Things to watch

- **Builds expire after 90 days.** Upload a new one before then if people are
  still playing.
- **Maincloud pauses after about a week with no traffic** on the free plan.
  If nobody has raced in a while, the first connection may fail or be slow
  until the database wakes up. Check the database's page on spacetimedb.com
  if races stop working.
- **Module changes:** if a build changes the server module, publish it to
  Maincloud (`spacetime publish` from your Mac) before testers get the build,
  or old and new clients may disagree.
- **Two players for live races:** the public link is the easy way to find a
  second racer. Ask friends to agree on a time, or use a private lobby code.
