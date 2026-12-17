Version: 2026-12-13.1
# BroBuddy Terms of Service and Privacy Policy

These terms apply to the BroBuddy desktop software: the Mac app, the Windows app, the local server and command-line tools that run on your own computer, and the download website. (The iPhone and iPad app has its own terms, shown inside that app.) BroBuddy is free, open-source software released under the MIT License. By choosing **I Agree**, or by downloading, installing or using BroBuddy, you accept these terms. If you do not agree, do not download or use BroBuddy.

## Part 1: Terms of Service

## 1. What BroBuddy is

BroBuddy is an AI assistant that runs on your own computer. When you ask it to, it can:
- see your screen (screenshots and the accessibility tree);
- move the mouse, type on the keyboard and open apps;
- run shell commands, scripts and AppleScript;
- search the web, read and write files, and answer you out loud;
- stream your computer's screen to your own iPhone or iPad over your local network or Tailscale, if you turn that on.

BroBuddy does not include an AI model. You bring your own: Claude Code or Codex CLI (through their official command-line tools and your own subscription), Ollama, LM Studio, or an AI provider with your own API key.

Sensitive actions, such as entering passwords, payments, keychain access and destructive commands, pause and wait for your approval. You can approve or deny each one.

## 2. Your responsibility

- **You are in control.** BroBuddy acts on your instructions on your computer. You are responsible for what you ask it to do and for every action you approve.
- **AI makes mistakes.** Answers can be wrong, out of date or incomplete, and an automated action can click the wrong thing. Check important results yourself, and read every approval request before you approve it.
- **Keep backups.** We are not responsible for lost files, data or settings caused by actions you asked for or approved.
- Do not use BroBuddy for medical, legal, financial or safety-critical decisions without checking with a qualified person.

## 3. Who can use BroBuddy

You must be at least 16 years old, or have permission from a parent or guardian who accepts these terms for you. You must have the right to control every computer and device you connect to BroBuddy.

## 4. No accounts

The desktop software has no accounts, no sign-in and no BroBuddy cloud. Nothing you do in it is tied to an identity, and there is nothing for us to delete or ban. Your AI tools may have their own accounts (for example your Claude, ChatGPT or Fish Audio account); those are between you and them.

## 5. Cost

BroBuddy is free. There are no plans, no payments and no paid features. If you connect an AI tool or provider that charges you (a subscription or an API key), that company bills you directly under its own terms. We do not see or control those charges.

## 6. Acceptable use

You must not:
- use BroBuddy for anything illegal, or to harm, harass, spy on or defraud anyone;
- control, watch or access a computer or device that you are not allowed to;
- create or spread malware, spam, or content that breaks the law;
- remove or change the approval gate in order to harm yourself or others.

## 7. Open-source license

BroBuddy's source code is available at https://github.com/huy100408/brobuddy under the MIT License (Copyright (c) 2026 Brian Nguyen (huy100408)). The license lets you use, copy, modify and share the code. It does not give you the right to present a modified copy as the official BroBuddy, or to use the BroBuddy name and mascot to suggest that we made or approve it. Third-party components keep their own licenses, listed in THIRD_PARTY_NOTICES.md. The software license is the MIT License alone: these terms (including the acceptable-use rules in section 6) cover how you use the BroBuddy app and download website, and add no conditions to the MIT License grant for the source code. We cannot limit, suspend or ban anyone: the software runs on your computer.

## 8. Third-party services

BroBuddy can work with services run by other companies, depending on what you turn on: the AI tool or provider you choose (such as Anthropic, OpenAI, Google, Ollama or LM Studio), voice services (such as Fish Audio, if you add your own key), weather, maps and location services (such as Open-Meteo, ipinfo.io and ArcGIS), and GitHub (downloads and update checks). Those services have their own terms and privacy policies. We are not responsible for them, and they may change or stop working.

## 9. Software, updates and integrity checks

- You may install and use BroBuddy on devices you own or control, under the MIT License.
- The Mac app checks for updates when it starts and tells you when a newer version is published. It never installs an update without your action; you download it from the official site and open it yourself. You can also run **brobuddy update** yourself. Updates are signed and checked before they are installed.
- BroBuddy checks that its own files have not been changed. The result stays on your computer.
- Some downloads are not signed by Apple or Microsoft, so your system may warn you before opening them. Only download BroBuddy from the official site, https://huy100408.github.io/jarvis-install/ , or build it yourself from the source.

## 10. No warranty

BroBuddy is provided **"as is"** and **"as available"**. To the fullest extent the law allows, we make no promises that it will be error-free, secure, always available, or fit for a particular purpose.

## 11. Limitation of liability

To the fullest extent the law allows, we are not liable for indirect, incidental or consequential damages, or for lost data, files, profits or business, that come from using or not being able to use BroBuddy, including actions BroBuddy took on your instructions or with your approval. Because BroBuddy is free, our total liability for any claim is limited to zero, except where the law does not allow us to limit it. Nothing in these terms limits rights that the law does not allow us to limit.

## 12. Ending these terms

You can stop at any time by uninstalling BroBuddy (**brobuddy uninstall**). Sections 2, 10, 11 and 14 continue to apply after these terms end. We may stop publishing BroBuddy at any time; copies you already have, and the source code, stay yours under the MIT License.

## 13. Changes to these terms

We may update these terms. When we do, we change the version date at the top, and the app and the download page ask you to accept the new version before you continue. If you do not accept, stop using BroBuddy.

## 14. Governing law

These terms are governed by the laws of Vietnam. We will first try to settle any dispute with you informally. If that fails, the dispute goes to a competent court in Vietnam, unless the law where you live gives you a different right.

## 15. Contact

Questions, bugs and privacy requests: open an issue at https://github.com/huy100408/brobuddy/issues. Security problems: see SECURITY.md in the repository. Do not post passwords, API keys or other private information in a public issue.

## Part 2: Privacy Policy

## 16. The short version

- BroBuddy on your computer runs locally. It has no accounts and no BroBuddy cloud, and we do not collect, store or sell your data.
- We run no server that receives your messages, screenshots, files or usage. We do not show ads and we do not use analytics or telemetry.
- When you use AI features, your message, and sometimes a screenshot, goes to the AI tool or provider **you** chose. With a local model (Ollama or LM Studio), it stays on your computer.

## 17. What stays on your device

- Your chats, settings, your chosen name and theme, and BroBuddy's memory and logs.
- AI provider keys you add yourself. On Mac they are kept in the macOS Keychain.
- Screen recordings and the live screen stream. The stream goes from your computer to your own iPhone or iPad, over your local network or Tailscale, and only if you turn remote access on.
- Passwords and other secrets you type in the **Secure Input** box. They go straight to the field that needs them and are never sent to the AI model or written to logs.

## 18. What we store in our cloud

Nothing. The desktop software has no BroBuddy cloud account, no cloud chat history, no usage counters and no payment records. The only thing we publish is the download website, which is hosted on GitHub Pages (see section 19).

## 19. What is sent to other services when you use BroBuddy

- **Your AI.** Your messages, the conversation so far, and, when BroBuddy needs to look at the screen, screenshots and on-screen text are sent to the AI tool or provider you chose. Claude Code and Codex CLI send them to Anthropic or OpenAI under your own account. A provider with your API key receives them directly. Ollama and LM Studio keep them on your computer. Read that company's privacy policy before you choose it.
- **Voice.** On Mac, speech recognition can use Apple's speech services, or the offline Whisper model that BroBuddy downloads. If you use a cloud voice service for spoken replies (Fish Audio, with your own key), the text of the reply is sent to it.
- **Web, weather, maps and location.** Web searches, weather lookups, maps and approximate location from your IP address are sent to the services that answer them.
- **Downloads and updates** come from GitHub, which can see your IP address. The Mac app asks GitHub Pages for the latest version number when it starts.

Each of these services handles your data under its own privacy policy.

## 20. Permissions BroBuddy asks for

- **Screen Recording** (Mac) and screen capture, so BroBuddy can see what is on the screen.
- **Accessibility** (Mac), so it can move the mouse and type.
- **Microphone and Speech Recognition**, only when you use voice input.
- **Local network**, to connect to your iPhone or iPad if you pair them.

You can turn these off in your system settings. Some features stop working without them.

## 21. Why we use your data

We do not use your data, because we do not receive it. On your own computer, BroBuddy uses what you give it only to do the tasks you ask for.

## 22. How long we keep it

We keep nothing. Data on your device stays until you delete it or uninstall BroBuddy. **brobuddy uninstall** removes the app, logs, settings and saved keys from that computer. Data held by the AI tool or provider you chose follows that company's retention rules.

## 23. Your rights

Because we hold no personal data about you, there is nothing for us to show, correct or delete. Your rights under Vietnam's Decree 13/2023/ND-CP on personal data protection, and under the laws where you live, apply to the companies that do hold your data, such as your AI provider. You can ask us anything about this policy (see section 15).

## 24. Security

We protect your data with approval for sensitive actions, Secure Input for secrets, a local server that only your computer can reach by default, and signed updates. No system is perfectly secure. The security design is described in SECURITY.md in the source repository.

## 25. Children

BroBuddy is not meant for children under 16 without a parent's or guardian's permission. We collect no data from anyone, including children.

## 26. Changes to this policy

When this policy changes, the version date at the top changes and you are asked to accept it again before you continue.
