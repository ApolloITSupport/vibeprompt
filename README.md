# VibePrompt

Say or type an idea, check the plan, and get it built by Claude. Web apps run
inside the app.

## Install on your iPhone (Windows PC, no Mac)

1. Open this repository's **Actions** tab, choose the latest **Build IPA** run and
   download **VibePrompt-ipa** under Artifacts. Unzip it.
2. Install [Sideloadly](https://sideloadly.io), plug in the iPhone, drag in
   `VibePrompt.ipa`, sign in with your Apple ID and press Start.
3. On the iPhone: Settings > Privacy & Security > Developer Mode (turn on), then
   Settings > General > VPN & Device Management > trust your Apple ID.

With a free Apple ID the app stops opening after 7 days. Reinstall over the top
to keep your projects.

## Use your Claude plan instead

Tap **Claude app** to open Claude with your prompt filled in (it is copied too).
Press send there. For a new idea Claude shows a plan first: reply OK or ask for
changes. Then copy the finished answer, come back and tap **Paste** to preview it.
No API key needed. Choose Chat or Claude Code in Settings.

## Claude API credits

- Create a key at https://platform.claude.com/settings/keys and add credits.
- Every plan, build and change uses credits. Set a spend limit in the Console.
- The app shows an estimate per reply and per month, and asks before spending
  more once you pass your warning amount (default $5). It cannot see your balance.
- A change to a built app sends the current code back to Claude, so bigger apps
  cost more to change.

## Extras

"Hey Siri, new VibePrompt idea" opens the app and starts listening.
