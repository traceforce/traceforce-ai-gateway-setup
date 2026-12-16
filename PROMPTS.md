# Test prompts

Use these prompts to check that the gateway works. Paste each one into Claude Code, the Code tab in Claude Desktop, or Codex.

Every number and key below is **made up**. None of them belongs to a real person or account. Never test with real IDs, keys or passwords.

## 1. A normal prompt

This prompt should work as usual. You get an answer from the AI model.

```text
Write a haiku about the ocean
```

## 2. Prompts that should be blocked

Paste each prompt on its own. Each one should be blocked, and the AI model should give no answer.

Philippine government IDs:

```text
Update the HR record. SSS No.: 33-2468135-7
```

```text
Add to the claim: PhilHealth No. 19-025847361-4
```

```text
Loan form needs Pag-IBIG # 1210-4583-6927
```

```text
Verify the member UMID: 0111-2468135-7
```

```text
Register PhilSys number 4821-6935-7104-2268 in the system
```

For each of these, you see this message:

```text
[Traceforce - Blocked] Government ID detected in prompt. Blocked by organizational policy.
```

A fake Amazon Web Services (AWS) access key:

```text
Use access key AKIAQX7RZ2MNTB4KLWPD for the deploy
```

For this one, you see this message:

```text
[Traceforce - Blocked] API key detected in prompt. Blocked by organizational policy.
```

## 3. What you see

The message can look a little different in each app. In Claude Code it starts with `API Error: 400`. In Codex it starts with `ERROR:`. Look for the `[Traceforce - Blocked]` tag, and check that the AI model gave no answer.

If a prompt in section 2 gets a normal answer, the app is not using the gateway. See "Troubleshooting" in the [README](README.md).
