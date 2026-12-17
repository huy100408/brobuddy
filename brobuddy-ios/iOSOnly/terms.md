Version: 2026-12-12.2
# BroBuddy Terms of Service and Privacy Policy

These terms apply to BroBuddy on iPhone and its companion apps, the cloud service behind them and the BroBuddy website. Please read them before you use BroBuddy. By choosing **I Agree**, or by using BroBuddy, you accept these terms. If you do not agree, do not use BroBuddy.

## Part 1: Terms of Service

## 1. What BroBuddy is

BroBuddy is an AI assistant. On your iPhone it works on its own: you can chat with it by typing or talking, and it can search the web for you. If you also connect your own computer, it can do the following on that computer when you ask it to:
- see your screen (screenshots and the accessibility tree);
- move the mouse, type on the keyboard and open apps;
- run shell commands, scripts and AppleScript;
- search the web, read and write files, and answer you out loud;
- stream your computer's screen to your own iPhone over your local network or Tailscale.

Sensitive actions, such as entering passwords, keychain access and destructive commands, pause and wait for your approval. You can approve or deny each one.

## 2. Your responsibility

- **You are in control.** BroBuddy acts on your instructions on your computer. You are responsible for what you ask it to do and for every action you approve.
- **AI makes mistakes.** Answers can be wrong, out of date or incomplete, and an automated action can click the wrong thing. Check important results yourself, and read every approval request before you approve it.
- **Keep backups.** We are not responsible for lost files, data or settings caused by actions you asked for or approved.
- Do not use BroBuddy for medical, legal, financial or safety-critical decisions without checking with a qualified person.

## 3. Who can use BroBuddy

You must be at least 16 years old, or have permission from a parent or guardian who accepts these terms for you. You must have the right to control every computer and device you connect to BroBuddy.

## 4. Accounts

- You sign in with your Apple or Google account, or continue as a guest where the app allows it.
- You can delete your account at any time in the iPhone app: Account, then Delete Account. This permanently deletes your account and everything stored with it in our cloud (profile, usage counts, synchronized chats and saved keys). Contact us (see section 15) if you cannot use the app.
- Keep your account and devices secure. You are responsible for activity on your account.
- One account is for one person. Do not share it, sell it or hand it over to anyone else.

## 5. Free use and limits

- The iPhone app is free. The built-in cloud chat has fair-use limits that can change; the app tells you when a limit is reached.
- The iPhone app does not sell anything.
- If you use your own AI provider key, that provider's own terms and any charges it makes apply to you directly. We do not see or control them.

## 6. Acceptable use

You must not:
- use BroBuddy for anything illegal, or to harm, harass, spy on or defraud anyone;
- control, watch or access a computer or device that you are not allowed to;
- create or spread malware, spam, or content that breaks the law;
- get around usage limits or suspensions, or abuse the free service with multiple accounts;
- attack, overload, reverse engineer or resell the BroBuddy cloud service;
- remove or change the approval gate in order to harm yourself or others.

## 7. Suspension and bans

We may limit, suspend or ban an account that breaks these terms or uses a modified copy of BroBuddy to get around limits. Where we can, we tell you the reason in the app. You can stop using BroBuddy at any time and uninstall it.

## 8. Third-party services

BroBuddy works with services run by other companies, including Google (sign-in), Supabase (accounts), AI model providers (such as Anthropic, OpenAI, Google and the AI gateway behind the free cloud chat), voice services (such as Fish Audio), weather, maps and location services (such as Open-Meteo, ipinfo.io and ArcGIS), and GitHub (downloads and updates). Those services have their own terms and privacy policies. We are not responsible for them, and they may change or stop working.

## 9. Software, updates and integrity checks

- We give you a personal, non-exclusive licence that you cannot pass on, to install and use BroBuddy on devices you own or control. We keep all other rights to BroBuddy, its name, logo and design.
- The Mac app checks for updates when it starts and tells you when a newer version is published. It never installs an update without your action; you download it from the official site and open it yourself. You can also run **brobuddy update** yourself.
- BroBuddy checks that its own files have not been changed. If they have, it may send us an integrity report (see Part 2).

## 10. No warranty

BroBuddy is provided **"as is"** and **"as available"**. To the fullest extent the law allows, we make no promises that it will be error-free, secure, always available, or fit for a particular purpose.

## 11. Limitation of liability

To the fullest extent the law allows, we are not liable for indirect, incidental or consequential damages, or for lost data, files, profits or business, that come from using or not being able to use BroBuddy, including actions BroBuddy took on your instructions or with your approval. Because the iPhone app is free, our total liability for any claim is limited as far as the law allows. Nothing in these terms limits rights that the law does not allow us to limit.

## 12. Ending these terms

You can stop at any time by uninstalling BroBuddy (**brobuddy uninstall**) and asking us to delete your account. We can end or suspend your access as described in section 7, or stop offering BroBuddy. Sections 2, 10, 11 and 14 continue to apply after these terms end.

## 13. Changes to these terms

We may update these terms. When we do, we change the version date at the top, and the app and the download page ask you to accept the new version before you continue. If you do not accept, stop using BroBuddy.

## 14. Governing law

These terms are governed by the laws of Vietnam. We will first try to settle any dispute with you informally. If that fails, the dispute goes to a competent court in Vietnam, unless the law where you live gives you a different right.

## 15. Contact

Questions, account deletion or privacy requests: open an issue at [BroBuddy support](https://github.com/huy100408/jarvis-install/issues) or use the contact option in the app. Do not post passwords or other private information in a public issue.

## Part 2: Privacy Policy

## 16. The short version

- Most of BroBuddy runs on your own computer. When cloud synchronization is enabled for your signed-in account, the cloud also stores the synchronized text history described below.
- Our cloud stores what is needed to run your account: your Apple or Google email and name, usage counts, integrity reports and, when sync is enabled, your account-linked chat history.
- Chat synchronization includes your messages and BroBuddy's final text replies. It does not include passwords, credentials, tokens, approval secrets, raw screen data, tool output or attachments by default.
- When you use AI features, your message, and sometimes a screenshot, is sent to an AI provider to get an answer.
- We do not sell your data and we do not show ads.

## 17. What stays on your device

- Your local chat cache, settings, your chosen name and theme. If you sign in and enable synchronization, the approved chat text is also copied to your account cloud so your other signed-in devices can read it.
- AI provider keys you add yourself. On Mac they are kept in the macOS Keychain, and on iPhone in the iPhone Keychain. The Fish Audio key is the one exception: when you are signed in, it is also stored in your account (see section 18).
- Screen recordings and the live screen stream. The stream goes from your computer to your own iPhone, over your local network or Tailscale, not through our servers.
- Passwords and other secrets you type in the **Secure Input** box. They go straight to the field that needs them and are never sent to the AI model or written to logs.

## 18. What we store in our cloud

When you sign in, our account service (hosted on Supabase) stores:
- the email and name from the Apple or Google account you sign in with (with Sign in with Apple you can hide your email; we then only see an Apple relay address);
- whether your account is suspended and why;
- usage counts, such as cloud messages used today and this month, for fair-use limits;
- integrity reports: your app version and the names of any BroBuddy files that were changed.
- your Fish Audio API key, if you save one while signed in, so your other signed-in devices can use it. It is encrypted at rest with a key we hold. Other users cannot read it, and only your signed-in account can retrieve it through the app. Removing the key in Settings deletes it from your account. Other provider keys are not stored in our cloud.

- chat synchronization data: the text of user messages and final BroBuddy assistant replies, together with thread titles and sync metadata, when synchronization is enabled. We exclude credentials, approval secrets, tokens, raw screen data, tool output and attachments from this sync projection by default. Deleting a synced chat sends a cloud tombstone so an offline device does not restore it; the tombstone is retained with the account's sync data. Use the account's cloud-history deletion control, or contact us under section 15, to request deletion of cloud chat history.

Our cloud chat service keeps short technical logs (for example, your account ID and whether a request succeeded or was refused). It does not save the content of your messages except for the account-linked synchronized chat history described above.

## 19. What is sent to other services when you use BroBuddy

- **AI providers.** Your messages, the conversation so far, and, when BroBuddy needs to look at the screen, screenshots and on-screen text are sent to an AI model to produce an answer. With the free cloud chat, this goes through our cloud service to our AI gateway. With your own key, it goes straight to the provider you chose.
- **Voice.** On Mac, speech recognition uses Apple's speech services. If you use a cloud voice service for spoken replies, the text of the reply is sent to it.
- **Web, weather, maps and location.** Web searches, weather lookups, maps and approximate location from your IP address are sent to the services that answer them.
- **Sign-in.** Apple or Google handles sign-in and shares your email (or an Apple relay address) and name with us.
- **Vietnamese voice.** When replies are spoken in Vietnamese on iPhone without your computer, the text of the reply is sent, with your sign-in token, to the BroBuddy voice server we run to read it aloud. It is not stored after the audio is made.
- **Downloads and updates** come from GitHub, which can see your IP address.

Each of these services handles your data under its own privacy policy.

## 20. Permissions BroBuddy asks for

- **Screen Recording** (Mac) and screen capture, so BroBuddy can see what is on the screen.
- **Accessibility** (Mac), so it can move the mouse and type.
- **Microphone and Speech Recognition**, only when you use voice input.
- **Local network** (iPhone), to connect to your computer.

You can turn these off in your system settings. Some features stop working without them.

## 21. Why we use your data

We use your data only to run BroBuddy: to sign you in, apply fair-use limits, prevent abuse and fraud, check app integrity, fix problems, and meet legal duties. We do not use it for advertising, and we do not sell or rent it.

## 22. How long we keep it

We keep account data while your account exists. Synced cloud chat is retained with that account unless you delete it or request deletion. Deleting a synced thread propagates a tombstone so stale offline copies do not come back. Some records may be kept longer where the law requires it. Data on your device stays until you delete it or uninstall BroBuddy. **brobuddy uninstall** removes the app, logs, settings, sign-in and saved keys from that computer; it does not by itself delete cloud account data.

## 23. Your rights

You can ask us to show, correct or delete your personal data, to take back your consent, or to stop using your data, including your rights under Vietnam's Decree 13/2023/ND-CP on personal data protection. Taking back your consent or deleting your account means you can no longer use the cloud features. You can delete your account yourself in the iPhone app (Account, then Delete Account). For any other request, contact us (see section 15).

## 24. Security

We protect your data with access controls on our database, encrypted connections, approval for sensitive actions, and Secure Input for secrets. No system is perfectly secure. If we learn of a breach that affects you, we will tell you as the law requires.

## 25. Children

BroBuddy is not meant for children under 16 without a parent's or guardian's permission. If you believe a child has given us data without permission, contact us and we will delete it.

## 26. Changes to this policy

When this policy changes, the version date at the top changes and you are asked to accept it again before you continue.
