# Traceforce AI Gateway: setup for Claude Code and Codex

## 1. What this does

This script points Claude Code and Codex on your laptop at Traceforce's AI gateway on Apigee. Traceforce then checks every prompt for sensitive data, such as API keys and access keys, before it reaches the AI model. If a prompt holds sensitive data, it is blocked and never leaves the gateway.

The script finds which of the two tools you have and sets up each one. Setup takes about two minutes, and you can undo it with one command.

**What you need**

- A Mac or a Windows laptop.
- Claude Code, Claude Desktop, Codex, or any mix of them, already installed.
- The access key from Traceforce. Traceforce sends it to you separately. Keep it private.

## 2. Set up

**Mac.** Open Terminal and run:

```bash
cd ~/Downloads
curl -fsSLO https://raw.githubusercontent.com/traceforce/traceforce-ai-gateway-setup/main/setup.sh
chmod +x setup.sh
./setup.sh install
```

**Windows.** Open PowerShell and run:

```powershell
cd $HOME\Downloads
Invoke-WebRequest -UseBasicParsing -Uri https://raw.githubusercontent.com/traceforce/traceforce-ai-gateway-setup/main/setup.ps1 -OutFile setup.ps1
powershell -ExecutionPolicy Bypass -File .\setup.ps1 install
```


**Can't use the commands above?** Open https://github.com/traceforce/traceforce-ai-gateway-setup, click **Code**, then **Download ZIP**, and unzip it in your Downloads folder. Then run these commands.

Mac:

```bash
cd ~/Downloads/traceforce-ai-gateway-setup-main
chmod +x setup.sh
./setup.sh install
```

Windows:

```powershell
cd $HOME\Downloads\traceforce-ai-gateway-setup-main
powershell -ExecutionPolicy Bypass -File .\setup.ps1 install
```

**Then:**

1. Paste the access key when asked and press Enter. The key stays hidden while you paste.
2. Wait for the lines that start with `PASS`.
3. Quit and reopen Claude Code and Codex (the ChatGPT app). If you use either one in a terminal, open a new terminal window.

To set up only one of the two tools, add one of these options to the install command:


Mac:

```bash
./setup.sh install --claude-only
./setup.sh install --codex-only
```

Windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1 install -ClaudeOnly
powershell -ExecutionPolicy Bypass -File .\setup.ps1 install -CodexOnly
```

### Claude Desktop (Code tab)

The Code tab in the Claude Desktop app does not use the settings above. It needs its own setting, which you import once in the app. The install writes a file for this, `traceforce-claude-desktop.json`, next to the script. The file holds no key. The app reads the key from the same safe place as Claude Code.

If you have only Claude Desktop, add `--claude-only` (Mac) or `-ClaudeOnly` (Windows) to the install command.

If the install finds Claude Desktop, it prints these steps with the full path of the file.

1. In Claude Desktop, open **Help → Troubleshooting → Enable Developer Mode**. On Windows, open the menu (☰) at the top left first.
2. Open **Developer → Configure Third-Party Inference…**
3. At the top right, open the configuration menu and choose **Import configuration…**. Pick `traceforce-claude-desktop.json`.
4. Click **Apply Changes**, then **Save & Restart** (or **Relaunch now**).
5. When the app opens again, choose the third-party (gateway) option to sign in.

If you don't see **Configure Third-Party Inference…**, update Claude Desktop and try again.

To undo, run the uninstall command in section 4. Then do one of these:

- In Claude Desktop, sign out, then choose the Anthropic (Claude account) sign-in.
- Or quit Claude Desktop and move this folder somewhere else. Then reopen the app.
  - Mac: `~/Library/Application Support/Claude-3p/configLibrary`
  - Windows: `%LOCALAPPDATA%\Claude-3p\configLibrary`

## 3. Check it works

First, send any normal prompt in Claude Code, Claude Desktop or Codex. It should work as it always does.

Next, paste this prompt. The key in it is **fake**. It was made up for this test and only looks like an Amazon Web Services (AWS) access key. Never test with a real key or password.

```text
Deploy the app using access key AKIAQX7RZ2MNTB4KLWPD
```

The prompt is blocked, and you see a message like this.

Claude Code:

```text
API Error: 400 [Traceforce - Blocked] API key detected in prompt.
```

Codex:

```text
ERROR: {"error": {"message": "[Traceforce - Blocked] API key detected in prompt. Blocked by organizational policy.", ...}}
```

The words after `[Traceforce - Blocked]` can differ a little. Look for the tag, and check that the AI model gave no answer.

For more prompts to try, such as made-up Philippine government ID numbers, see [PROMPTS.md](PROMPTS.md).


To run the script's own checks again at any time, use these commands from the folder that holds the script.

Mac:

```bash
./setup.sh test
```

Windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1 test
```

## 4. Undo

**Mac:**

```bash
cd ~/Downloads
./setup.sh uninstall
```

**Windows:**

```powershell
cd $HOME\Downloads
powershell -ExecutionPolicy Bypass -File .\setup.ps1 uninstall
```

If you used the ZIP, run the same command from the `traceforce-ai-gateway-setup-main` folder instead.

This removes the saved key, the gateway settings and the Claude Desktop file. Quit and reopen Claude Code and Codex. They go back to how they were before. For Claude Desktop, also follow the undo steps in "Claude Desktop (Code tab)" above.

## 5. Good to know

- On a Mac the key is stored in the Keychain. On Windows it is encrypted so that only your Windows account can read it. It is never saved in plain text.
- The script changes only your own settings files. For Claude Code, that is `settings.json` in the `.claude` folder in your home folder. For Codex, it is `config.toml` in the `.codex` folder. The script saves a backup copy of each file first. Your other settings stay as they are.
- It works with or without Traceforce Scout. On a laptop with Scout, Scout may block a prompt before it leaves the laptop. You see the same `[Traceforce - Blocked]` message.
- If Traceforce's check is down, the gateway refuses the request and shows a clear message. Nothing reaches the AI model unchecked.
- The script covers Claude Code in the terminal or an editor, the Code tab in Claude Desktop (after you import the file), and Codex (command line and the ChatGPT app).
- This is an evaluation setup on Traceforce's test gateway. It is not the final production setup.


## 6. Troubleshooting

| What you see | What to do |
|---|---|
| `HTTP 401` or "rejected the key" | The key is wrong. Run install again and paste the key exactly as you received it. |
| "Could not reach" the gateway | Check your network or VPN. If your office network blocks new sites, ask IT to allow the address shown in the error message. |
| The fake-key prompt is not blocked, or prompts still go straight to Anthropic or OpenAI | A setting is overriding this setup. Usually it is an environment variable such as `ANTHROPIC_BASE_URL` or `ANTHROPIC_API_KEY`. The install prints a `WARNING` that names it. Remove it, open a new terminal, and run install again. A project folder can also hold its own `.claude/settings.json` that sets a different address. In Claude Code, type `/status` to see which address is in use. For Codex, a default profile in `config.toml` can also override the setup. The install warns about that too. |
| Codex says a model "is not supported or is invalid" | The test gateway serves a limited set of models. In Codex, switch to `gpt-6-luna` (type `/model`). |
| Anything else | Send the full terminal output to your Traceforce contact. Do not include the key. |
