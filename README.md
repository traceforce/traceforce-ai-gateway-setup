# Traceforce AI Gateway: setup for Claude Code, Claude Desktop and Codex

This setup sends your AI coding tools through Traceforce's test gateway on Apigee. Traceforce checks each prompt for sensitive data, such as API keys and government ID numbers. A prompt with sensitive data is blocked at the gateway and never reaches the AI model.

**You need:** a Mac or Windows laptop, the tools you use (Claude Code, Claude Desktop, Codex) already installed, and the trial access key below.

**Trial access key:**

```text
Xf1UGEBq6W70B1w2LjngcXoeR6jVisAh3tPnr2amHKGOFbwG
```

## 1. Claude Code and Codex: run the script

**Mac** (Terminal):

```bash
cd ~/Downloads
curl -fsSLO https://raw.githubusercontent.com/traceforce/traceforce-ai-gateway-setup/main/setup.sh
chmod +x setup.sh
./setup.sh install
```

**Windows** (PowerShell):

```powershell
cd $HOME\Downloads
Invoke-WebRequest -UseBasicParsing -Uri https://raw.githubusercontent.com/traceforce/traceforce-ai-gateway-setup/main/setup.ps1 -OutFile setup.ps1
powershell -ExecutionPolicy Bypass -File .\setup.ps1 install
```

Paste the access key when asked. Wait for the `PASS` lines. Then quit and reopen Claude Code and Codex, or open a new terminal.

This also covers Codex in the ChatGPT app. Quit the app fully (Cmd+Q on Mac), reopen it, and start a **Local** Codex task. Cloud tasks do not use the gateway.

To set up one tool only, add `--claude-only` or `--codex-only` on Mac, or `-ClaudeOnly` or `-CodexOnly` on Windows.

## 2. Claude Desktop (Code tab): set it in the app

Claude Desktop does not read the script's settings. Set it once in the app:

1. Open **Help → Troubleshooting → Enable Developer Mode**. On Windows, open the menu (☰) at the top left first.
2. Open **Developer → Configure Third-Party Inference…**
3. Under **Connection**, choose **Gateway**.
4. Set these fields:
   - Credential kind: **Static API key**
   - Gateway base URL: `https://34-160-202-203.nip.io/anthropic`
   - Gateway API key: the trial access key above
   - Gateway auth scheme: **x-api-key**
5. Click **Test connection**. It should turn green.
6. Click **Apply Changes**, then **Save & Restart**. At sign-in, choose the gateway option.

To undo, open the same screen and set **Connection** back to **Claude API**. Then restart the app.

## 3. Check that it works

Send a normal prompt first. It should work as usual.

Then send this prompt. The key in it is **fake**. Never test with a real key.

```text
Deploy the app using access key AKIAQX7RZ2MNTB4KLWPD
```

The prompt is blocked, and the AI model gives no answer. The message contains `[Traceforce - Blocked] API key detected in prompt.` In Claude Code it starts with `API Error: 400`, and in Codex it starts with `ERROR:`. Claude Desktop shows "Invalid request" and no answer.

For more test prompts, such as made-up Philippine government IDs, see [PROMPTS.md](PROMPTS.md).

## 4. Undo the script

Run this from the folder that holds the script:

```bash
./setup.sh uninstall
```

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1 uninstall
```

This removes the saved key and the gateway settings. Your other settings stay as they were.

## 5. Good to know

- The key is stored in the Mac Keychain or, on Windows, encrypted for your account only. It is never saved in plain text.
- The script backs up `~/.claude/settings.json` and `~/.codex/config.toml` before it changes them.
- If Traceforce's check is down, the gateway refuses the request. Nothing reaches the AI model unchecked.
- This is a test gateway for evaluation. In a company rollout, IT pushes these settings to every laptop with device management (MDM), so engineers do not set anything by hand.

## 6. Troubleshooting

| What you see | What to do |
|---|---|
| `HTTP 401` or "rejected the key" | The key is wrong. Run install again and paste the key exactly. |
| "Could not reach" the gateway | Check your network or VPN. Ask IT to allow the gateway address. |
| The fake-key prompt gets a normal answer | Something overrides the setup, often `ANTHROPIC_BASE_URL` or `ANTHROPIC_API_KEY`. The install prints a `WARNING` naming it. Remove it and run install again. |
| Codex says a model "is not supported" | Type `/model` in Codex and choose `gpt-6-luna`. |
| Anything else | Send the full output to your Traceforce contact, without the key. |
