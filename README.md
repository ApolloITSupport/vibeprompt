# VibePrompt

Type or say what you want. It becomes a structured coding prompt you can edit,
build it using your ChatGPT, Copilot or Claude plan, or send it to another app.

## Install on your iPhone (Windows PC, no Mac)

1. Create a **public** GitHub repository. ChatGPT plan sign-in is offered to
   open-source apps, and public repositories get free build minutes. Your keys
   and tokens stay in the iPhone Keychain, never in the code.
2. Upload everything in this folder, keeping the structure. The `.github` folder
   is hidden on some systems; check it uploaded. With git:

       git init
       git add .
       git commit -m "VibePrompt"
       git branch -M main
       git remote add origin https://github.com/YOURNAME/vibeprompt.git
       git push -u origin main

3. Open the repository's **Actions** tab, wait for **Build IPA** to finish, then
   download **VibePrompt-ipa** and unzip it.
4. Install [Sideloadly](https://sideloadly.io) on your PC, plug in the iPhone,
   drag in `VibePrompt.ipa`, sign in with your Apple ID and press Start.
5. On the iPhone: Settings > Privacy & Security > Developer Mode (turn on), then
   Settings > General > VPN & Device Management > trust your Apple ID.

With a free Apple ID the app stops opening after 7 days. Reinstall it over the
top (do not delete it first, or you lose history) or use SideStore to refresh it
on the phone. A paid Apple Developer account lasts a year.

## Your subscriptions come first

| Route | What pays | Set up |
|---|---|---|
| ChatGPT | Your ChatGPT plan | Settings > Sign in with ChatGPT |
| Copilot | Your paid Copilot plan | Repository + fine-grained token (Agent tasks: read and write) |
| Claude Code / Claude app | Your Claude plan | Install the Claude app. VibePrompt opens it with your prompt |
| Apple on device | Free | iOS 26+ with Apple Intelligence |
| Claude API / OpenAI API | **Credits** | Optional API key. You are warned before every request |

- The app never switches to a paid route by itself.
- When your ChatGPT limit runs out you get an error. Keep credit use off for
  VibePrompt at https://chatgpt.com/settings/usage, because the app cannot see
  whether ChatGPT is spending credits.
- The app cannot read your remaining allowance or credit balance.
- Claude does not let other apps sign in with your plan, so the answer appears
  in Claude's app. Copy it and use **Paste** to preview it here.
- Claude Code links need a Claude plan that includes Claude Code.
- Copilot works on a repository and opens a pull request. It can't write the
  prompt; use ChatGPT or Apple for that.

Siri itself cannot be called by other apps, but it can open this one:
"Hey Siri, new VibePrompt idea".

## Limits

- Web app results can be previewed in the app. Swift and PowerShell cannot run on the phone.
- Stay in the app while it is building; iOS may drop the request if you leave.
