import SwiftUI

// iPhone tabs besides Home: Mac connection, account and sign-in. Presentational only (values in,
// actions out) so the Mac snapshot harness can draw them; the iOS wrappers wire the real services.

/// "Mac" tab: explains pairing with the mascot, or shows the connected Mac.
struct PhoneComputerView<Screen: View>: View {
    let status: PhoneLinkStatus
    let vi: Bool
    var host: String = ""
    var daysLeft: Int = 0
    var details: [(String, String)] = []
    var onConnect: () -> Void = {}
    var onRetry: () -> Void = {}
    @ViewBuilder var screen: () -> Screen

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                PhoneTitle(title: vi ? "Máy Mac của \(BuddyAddress.you())" : "Your Mac",
                           subtitle: status.macLabel(vi: vi),
                           pose: status == .connected ? .success : .normal)
                switch status {
                case .phone: intro
                case .computerOffline: offline
                case .connected: connected
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
    }

    private var intro: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                BuddyMascot(pose: .typing, size: 190).buddyHeroInsets(190)
                Text(vi ? "Kết nối với BroBuddy trên máy Mac" : "Connect to BroBuddy on your Mac")
                    .font(Buddy.display(24)).foregroundStyle(Buddy.ink).multilineTextAlignment(.center)
                Text(vi ? "Không bắt buộc. Khi đã nối, BroBuddy trên iPhone có thể xem màn hình Mac và hỏi \(BuddyAddress.you()) trước khi làm việc quan trọng."
                        : "Optional. Once connected, BroBuddy on your iPhone can see your Mac's screen and ask you before anything important.")
                    .font(Buddy.text(15)).foregroundStyle(Buddy.inkSoft).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PhoneCard(title: vi ? "Cách nối" : "How to connect", icon: "qrcode") {
                VStack(alignment: .leading, spacing: 12) {
                    PhoneStep(number: 1, text: vi ? "Mở BroBuddy trên máy Mac." : "Open BroBuddy on your Mac.")
                    PhoneStep(number: 2, text: vi ? "Vào Cài đặt → Kết nối iPhone." : "Go to Settings → Pair your iPhone.")
                    PhoneStep(number: 3, text: vi ? "Bấm nút bên dưới, quét mã hoặc nhập 6 chữ số." : "Tap the button below, then scan the code or type the 6 digits.")
                }
            }
            PhoneButton(title: vi ? "Kết nối với máy tính" : "Connect to your computer", icon: "link", action: onConnect)
            Text(vi ? "BroBuddy vẫn trò chuyện được ngay trên iPhone này, không cần máy Mac."
                    : "BroBuddy still chats right here on this iPhone, no Mac needed.")
                .font(Buddy.text(13.5)).foregroundStyle(Buddy.inkFaint).multilineTextAlignment(.center)
        }
    }

    private var offline: some View {
        VStack(spacing: 16) {
            BuddyEmptyState(pose: .sleeping,
                            title: vi ? "Máy Mac đang nghỉ" : "Your Mac is taking a nap",
                            message: vi ? "Mở BroBuddy trên Mac (cùng mạng Wi-Fi) rồi thử lại. BroBuddy vẫn trả lời trên iPhone này."
                                        : "Open BroBuddy on your Mac (same Wi-Fi), then try again. BroBuddy still works on this iPhone.")
                .frame(maxHeight: 360)
            PhoneButton(title: vi ? "Thử lại" : "Try again", icon: "arrow.clockwise", action: onRetry)
            PhoneButton(title: vi ? "Quản lý kết nối" : "Manage connection", style: .secondary, action: onConnect)
        }
    }

    private var connected: some View {
        VStack(spacing: 16) {
            PhoneCard(title: vi ? "Màn hình Mac" : "Mac screen", icon: "display") {
                screen()
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            PhoneCard(title: vi ? "Kết nối" : "Connection", icon: "wifi",
                      footer: vi ? "Khóa kết nối còn \(daysLeft) ngày. Hủy ghép nối vẫn giữ BroBuddy chạy trên iPhone."
                                 : "Connection key valid for \(daysLeft) more day(s). Unpairing keeps BroBuddy working on this iPhone.") {
                VStack(spacing: 10) {
                    row(vi ? "Máy Mac" : "Mac", host)
                    ForEach(Array(details.enumerated()), id: \.offset) { _, pair in row(pair.0, pair.1) }
                }
            }
            PhoneButton(title: vi ? "Quản lý kết nối" : "Manage connection", style: .secondary, action: onConnect)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(Buddy.text(15)).foregroundStyle(Buddy.inkSoft)
            Spacer()
            Text(value).font(Buddy.text(15, .semibold)).foregroundStyle(Buddy.ink).lineLimit(1)
        }
        .frame(minHeight: 28)
    }
}

/// First screen for a phone with no account: the waving hero, Apple + Google, terms.
struct PhoneSignInContent<Apple: View, Extra: View>: View {
    let vi: Bool
    let busy: Bool
    let message: String
    var showSyncFromMac = false
    var syncing = false
    var onGoogle: () -> Void = {}
    var onCancel: () -> Void = {}
    var onSyncFromMac: () -> Void = {}
    @ViewBuilder var appleButton: () -> Apple
    /// Connection settings and the terms reader (live state, built by the caller).
    @ViewBuilder var footer: () -> Extra

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                BuddySpeechBubble(tail: .bottom) {
                    Text(vi ? "Chào \(BuddyAddress.you())! BroBuddy đây." : "Hi! I'm BroBuddy.")
                        .font(Buddy.text(16, .bold)).foregroundStyle(Buddy.ink)
                }
                BuddyMascot(pose: .normal, size: 240).buddyHeroInsets(240)
                Text(vi ? "Chào mừng đến với BroBuddy" : "Welcome to BroBuddy")
                    .font(Buddy.display(30)).foregroundStyle(Buddy.ink).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(vi ? "Người bạn AI dễ thương trên iPhone. Đăng nhập để bắt đầu trò chuyện."
                        : "Your cute AI buddy. Sign in to chat right here on your iPhone.")
                    .font(Buddy.text(16)).foregroundStyle(Buddy.inkSoft).multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                VStack(spacing: 12) {
                    appleButton().frame(height: 52).clipShape(Capsule())
                    PhoneButton(title: busy ? (vi ? "Đang mở Google…" : "Opening Google Sign-In…") : (vi ? "Tiếp tục với Google" : "Continue with Google"),
                                style: .secondary, busy: busy, action: onGoogle)
                        .disabled(busy)
                        .accessibilityIdentifier("Continue with Google")
                    if busy {
                        Button(vi ? "Hủy đăng nhập" : "Cancel sign-in", action: onCancel)
                            .font(Buddy.text(15, .semibold)).foregroundStyle(Buddy.accentInk).frame(minHeight: 44)
                    }
                    if showSyncFromMac {
                        PhoneButton(title: syncing ? (vi ? "Đang lấy từ Mac…" : "Syncing from Mac…") : (vi ? "Lấy tài khoản từ Mac đã ghép" : "Sync Account from Paired Mac"),
                                    icon: "laptopcomputer.and.iphone", style: .secondary, busy: syncing, action: onSyncFromMac)
                            .disabled(busy || syncing)
                            .accessibilityIdentifier("Sync Account from Paired Mac")
                    }
                    if !message.isEmpty {
                        Text(message).font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.coral)
                            .multilineTextAlignment(.center).textSelection(.enabled)
                    }
                }
                .padding(.top, 6)
                Text(vi ? "Apple hoặc Google lo phần đăng nhập. BroBuddy không bao giờ thấy mật khẩu của \(BuddyAddress.you())."
                        : "Apple or Google handles sign-in. BroBuddy never sees your password.")
                    .font(Buddy.text(13)).foregroundStyle(Buddy.inkFaint).multilineTextAlignment(.center)
                footer()
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .background(BuddySkyBackground())
    }
}

/// Account tab: who is signed in, sign out, Delete Account, terms.
struct PhoneAccountContent<Avatar: View, SignIn: View, Terms: View>: View {
    let vi: Bool
    let name: String?
    let email: String?
    let busy: Bool
    let message: String
    var deleteTitle: String = "Delete Account"
    var deleteFooter: String = ""
    var onRefresh: () -> Void = {}
    var onSignOut: () -> Void = {}
    var onDelete: () -> Void = {}
    @ViewBuilder var avatar: () -> Avatar
    /// Apple + Google buttons for a guest using the phone through a computer.
    @ViewBuilder var signIn: () -> SignIn
    @ViewBuilder var terms: () -> Terms

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                PhoneTitle(title: vi ? "Tài khoản" : "Account", pose: .normal)
                if let name {
                    PhoneCard {
                        HStack(spacing: 14) {
                            avatar()
                            VStack(alignment: .leading, spacing: 4) {
                                Text(name).font(Buddy.display(21, .bold)).foregroundStyle(Buddy.ink)
                                if let email {
                                    Text(email).font(Buddy.text(15)).foregroundStyle(Buddy.inkSoft).textSelection(.enabled)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        PhoneButton(title: vi ? "Đăng xuất" : "Sign out", icon: "rectangle.portrait.and.arrow.right",
                                    style: .secondary, action: onSignOut)
                    }
                    PhoneCard(title: vi ? "Miễn phí trên iPhone" : "Free on iPhone", icon: "heart.fill") {
                        Text(vi ? "BroBuddy miễn phí trên iPhone. Trò chuyện qua đám mây có thể có giới hạn sử dụng hợp lý, và BroBuddy sẽ báo khi \(BuddyAddress.you()) chạm tới."
                                : "BroBuddy is free on iPhone. The built-in cloud chat can have fair-use limits, and BroBuddy tells you if you reach one.")
                            .font(Buddy.text(15)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                        PhoneButton(title: vi ? "Làm mới tài khoản" : "Refresh Account Status", icon: "arrow.clockwise",
                                    style: .secondary, action: onRefresh)
                    }
                    PhoneCard(footer: deleteFooter) {
                        PhoneButton(title: deleteTitle, icon: "trash", style: .danger, action: onDelete).disabled(busy)
                    }
                } else {
                    PhoneCard(title: vi ? "Chưa đăng nhập" : "Not signed in", icon: "person.crop.circle") {
                        Text(vi ? "Bạn đang dùng BroBuddy qua máy tính, không có tài khoản. Đăng nhập để trò chuyện trên iPhone và đồng bộ các cuộc trò chuyện."
                                : "You're using BroBuddy through your computer, without an account. Sign in to use the built-in cloud chat on this phone and to sync your chats.")
                            .font(Buddy.text(15)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                        signIn()
                    }
                }
                PhoneCard(title: vi ? "Quyền riêng tư" : "Privacy", icon: "lock.fill") { terms() }
                if !message.isEmpty {
                    Text(message).font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.coral)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
    }
}
