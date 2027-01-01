#if os(iOS)
import Combine
import UIKit

/// The iPhone 我的 tab: account header, downloads, the signed-in library
/// shortcuts and the user's playlists, as an inset-grouped `UITableView`.
/// Plain table cells with manual Auto Layout avoid the iOS 15
/// `_UISystemBackgroundView` "configuration != nil" list-cell crash.
final class IOSLibraryViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private enum Section: Hashable {
        case account, downloads, music, created, subscribed
    }

    private enum Item: Hashable {
        case syncedLogins
        case profile
        case login
        case downloaded
        case liked(Int)
        case daily, recents, collections, cloud
        case podcasts
        case playlist(id: Int, section: Section)
    }

    private struct ListSection {
        let kind: Section
        var header: String?
        var showsAdd: Bool = false
        var rows: [Item]
    }

    private let account = AccountStore.shared
    private let sync = SyncService.shared
    private var tableView: UITableView!
    private var displaySections: [ListSection] = []
    private var playlists: [Int: PlaylistSummary] = [:]
    private var bag = CancellableBag()

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = String(localized: "我的")
        navigationItem.largeTitleDisplayMode = .always
        let settings = UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain,
                                       target: self, action: #selector(openSettings))
        settings.accessibilityLabel = String(localized: "设置")
        navigationItem.rightBarButtonItem = settings

        tableView = UITableView(frame: view.bounds, style: .insetGrouped)
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 44
        tableView.backgroundColor = .systemGroupedBackground
        // The last row keeps the breathing margin above the player chrome.
        tableView.contentInset.bottom = Theme.Layout.scrollBreathingMargin
        tableView.register(LibraryNavigationCell.self, forCellReuseIdentifier: "navigation")
        tableView.register(LibraryPlaylistCell.self, forCellReuseIdentifier: "playlist")
        tableView.register(LibraryProfileCell.self, forCellReuseIdentifier: "profile")
        tableView.register(LibraryLoginCell.self, forCellReuseIdentifier: "login")
        tableView.register(LibrarySyncedLoginsCell.self, forCellReuseIdentifier: "syncedLogins")
        tableView.register(LibrarySectionHeaderView.self, forHeaderFooterViewReuseIdentifier: "header")
        view.addSubview(tableView)
        adoptContentScrollView(tableView)

        rebuild()
        coalescedChanges(of: account, sync) { [weak self] in self?.rebuild() }
            .store(in: &bag)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let selected = tableView.indexPathForSelectedRow {
            if let coordinator = transitionCoordinator {
                coordinator.animate { _ in
                    self.tableView.deselectRow(at: selected, animated: true)
                } completion: { context in
                    if context.isCancelled {
                        self.tableView.selectRow(at: selected, animated: false, scrollPosition: .none)
                    }
                }
            } else {
                tableView.deselectRow(at: selected, animated: animated)
            }
        }
    }

    // MARK: Data

    private var showsSyncedLogins: Bool {
        sync.enabled && sync.connected && account.isBootstrapped
            && account.authenticatedAccountID == nil && !sync.logins.isEmpty
    }

    private func rebuild() {
        var sections: [ListSection] = []

        var accountRows: [Item] = []
        if showsSyncedLogins { accountRows.append(.syncedLogins) }
        accountRows.append(account.profile == nil ? .login : .profile)
        sections.append(ListSection(kind: .account, rows: accountRows))

        sections.append(ListSection(kind: .downloads, rows: [.downloaded, .podcasts]))

        var lookup: [Int: PlaylistSummary] = [:]
        if account.hasAuthCookie {
            var music: [Item] = []
            if let liked = account.likedSongsPlaylist { music.append(.liked(liked.id)) }
            music += [.daily, .recents, .collections, .cloud]
            sections.append(ListSection(kind: .music, header: String(localized: "我的音乐"), rows: music))

            let created = account.createdPlaylists
            if !created.isEmpty {
                sections.append(ListSection(kind: .created, header: String(localized: "创建的歌单"),
                                            showsAdd: true, rows: created.map { .playlist(id: $0.id, section: .created) }))
            }
            let subscribed = account.subscribedPlaylists
            if !subscribed.isEmpty {
                sections.append(ListSection(kind: .subscribed, header: String(localized: "收藏的歌单"),
                                            rows: subscribed.map { .playlist(id: $0.id, section: .subscribed) }))
            }
            for playlist in created + subscribed { lookup[playlist.id] = playlist }
        }
        playlists = lookup
        displaySections = sections
        tableView.reloadData()
    }

    // MARK: UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int { displaySections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard displaySections.indices.contains(section) else { return 0 }
        return displaySections[section].rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard displaySections.indices.contains(indexPath.section) else {
            return UITableViewCell(style: .default, reuseIdentifier: nil)
        }
        let item = displaySections[indexPath.section].rows[indexPath.row]
        switch item {
        case .syncedLogins:
            return tableView.dequeueReusableCell(withIdentifier: "syncedLogins", for: indexPath)
        case .profile:
            let cell = tableView.dequeueReusableCell(withIdentifier: "profile", for: indexPath) as! LibraryProfileCell
            cell.show(account.profile)
            return cell
        case .login:
            return tableView.dequeueReusableCell(withIdentifier: "login", for: indexPath)
        case .playlist(let id, _):
            let cell = tableView.dequeueReusableCell(withIdentifier: "playlist", for: indexPath) as! LibraryPlaylistCell
            if let playlist = playlists[id] { cell.show(playlist) }
            cell.accessoryType = .disclosureIndicator
            return cell
        default:
            let cell = tableView.dequeueReusableCell(withIdentifier: "navigation", for: indexPath) as! LibraryNavigationCell
            let (title, symbol) = Self.navigationRow(for: item)
            let isLiked: Bool
            if case .liked = item { isLiked = true } else { isLiked = false }
            cell.show(title: title, symbol: symbol, accent: isLiked)
            cell.accessoryType = .disclosureIndicator
            return cell
        }
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard displaySections.indices.contains(section) else { return nil }
        let info = displaySections[section]
        guard info.header != nil else { return nil }
        let view = tableView.dequeueReusableHeaderFooterView(withIdentifier: "header") as! LibrarySectionHeaderView
        view.titleLabel.text = info.header
        view.trailingButton.isHidden = !info.showsAdd
        view.onAdd = { [weak self] in self?.promptNewPlaylist() }
        return view
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        guard displaySections.indices.contains(section), displaySections[section].header != nil else { return 0 }
        return 36
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard displaySections.indices.contains(indexPath.section) else { return false }
        let item = displaySections[indexPath.section].rows[indexPath.row]
        return item != .profile && item != .syncedLogins
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard displaySections.indices.contains(indexPath.section) else { return }
        let item = displaySections[indexPath.section].rows[indexPath.row]
        let destination: Destination?
        switch item {
        case .login:
            tableView.deselectRow(at: indexPath, animated: true)
            AppRouter.shared.openLogin()
            return
        case .downloaded: destination = .downloaded
        case .liked(let id): destination = .playlist(id)
        case .daily: destination = .daily
        case .recents: destination = .recents
        case .collections: destination = .collections
        case .podcasts: destination = .podcasts
        case .cloud: destination = .cloud
        case .playlist(let id, _): destination = .playlist(id)
        case .profile, .syncedLogins: destination = nil
        }
        guard let destination else { return }
        if let navigationController {
            navigationController.pushDestination(destination)
        } else {
            AppRouter.shared.open(destination)
        }
    }

    private static func navigationRow(for item: Item) -> (String, String) {
        switch item {
        case .downloaded: return (String(localized: "已下载"), "arrow.down.circle.fill")
        case .liked: return (String(localized: "我喜欢的音乐"), "heart.fill")
        case .daily: return (String(localized: "每日推荐"), "calendar")
        case .recents: return (String(localized: "最近播放"), "clock.fill")
        case .collections: return (String(localized: "我的收藏"), "star.fill")
        case .podcasts: return (String(localized: "播客"), "mic.fill")
        case .cloud: return (String(localized: "音乐云盘"), "icloud.fill")
        default: return ("", "circle")
        }
    }

    // MARK: Actions

    @objc private func openSettings() {
        AppRouter.shared.presentSettings()
    }

    private func promptNewPlaylist() {
        let alert = UIAlertController(title: String(localized: "新建歌单"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = String(localized: "歌单名称") }
        alert.addAction(UIAlertAction(title: String(localized: "创建"), style: .default) { [weak alert, weak self] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty, let self else { return }
            Task {
                do {
                    try await MusicAPI.createPlaylist(name: name, isPrivate: false)
                    await self.account.refreshLibrary()
                    ToastCenter.shared.show(String(localized: "歌单已创建"))
                } catch {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        })
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        present(alert, animated: true)
    }
}

// MARK: - Cells (manual Auto Layout)

private final class LibraryNavigationCell: UITableViewCell {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        let row = UIStackView(arrangedSubviews: [iconView, titleLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let guide = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            row.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(title: String, symbol: String, accent: Bool) {
        titleLabel.text = title
        titleLabel.textColor = accent ? NativeTheme.accent : .label
        iconView.image = UIImage(systemName: symbol)
        iconView.tintColor = NativeTheme.accent
    }
}

/// Playlist row: 32pt rounded cover, 14pt name, track count caption.
private final class LibraryPlaylistCell: UITableViewCell {
    private let cover = ArtworkImageView()
    private let nameLabel = UILabel()
    private let countLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        cover.shape = .rounded(6)
        cover.placeholderSymbolPointSize = 12
        cover.animatesReveal = false
        nameLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 14))
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .label
        countLabel.font = .preferredFont(forTextStyle: .caption1)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = .secondaryLabel
        let labels = UIStackView(arrangedSubviews: [nameLabel, countLabel])
        labels.axis = .vertical
        labels.spacing = 1
        let row = UIStackView(arrangedSubviews: [cover, labels])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let guide = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            cover.widthAnchor.constraint(equalToConstant: 32),
            cover.heightAnchor.constraint(equalToConstant: 32),
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            row.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ playlist: PlaylistSummary) {
        nameLabel.text = playlist.name
        countLabel.text = String(localized: "\(playlist.trackCount) 首")
        cover.setURL(playlist.coverURL?.resizedImageURL(80))
        accessibilityLabel = "\(playlist.name)，\(countLabel.text ?? "")"
    }
}

/// Grouped section header with an optional trailing "+" (new playlist) button.
private final class LibrarySectionHeaderView: UITableViewHeaderFooterView {
    let titleLabel = UILabel()
    let trailingButton = UIButton(type: .system)
    var onAdd: (() -> Void)?

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .secondaryLabel
        trailingButton.setImage(UIImage(systemName: "plus",
                                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
                                for: .normal)
        trailingButton.tintColor = NativeTheme.accent
        trailingButton.accessibilityLabel = String(localized: "新建歌单")
        trailingButton.addTarget(self, action: #selector(addTapped), for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [titleLabel, trailingButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let guide = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            trailingButton.widthAnchor.constraint(equalToConstant: 32),
            trailingButton.heightAnchor.constraint(equalToConstant: 28),
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            row.topAnchor.constraint(equalTo: guide.topAnchor),
            row.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func addTapped() { onAdd?() }
}

/// Signed-in header: 52pt avatar, nickname (+ VIP), signature.
private final class LibraryProfileCell: UITableViewCell {
    private let avatar = ArtworkImageView()
    private let nameLabel = UILabel()
    private let vipBadge = VIPBadgeView()
    private let signatureLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        avatar.shape = .circle
        nameLabel.font = .preferredFont(forTextStyle: .headline)
        nameLabel.adjustsFontForContentSizeCategory = true
        signatureLabel.font = .preferredFont(forTextStyle: .caption1)
        signatureLabel.adjustsFontForContentSizeCategory = true
        signatureLabel.textColor = .secondaryLabel
        let nameRow = UIStackView(arrangedSubviews: [nameLabel, vipBadge])
        nameRow.spacing = 6
        nameRow.alignment = .center
        let labels = UIStackView(arrangedSubviews: [nameRow, signatureLabel])
        labels.axis = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        let row = UIStackView(arrangedSubviews: [avatar, labels])
        row.spacing = 14
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let guide = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 52),
            avatar.heightAnchor.constraint(equalToConstant: 52),
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor),
            row.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -4),
        ])
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ profile: UserProfile?) {
        nameLabel.text = profile?.nickname
        vipBadge.isHidden = (profile?.vipType ?? 0) <= 0
        let signature = profile?.signature ?? ""
        signatureLabel.text = signature
        signatureLabel.isHidden = signature.isEmpty
        avatar.setURL(profile?.avatarUrl?.resizedImageURL(128))
        accessibilityLabel = [profile?.nickname, vipBadge.isHidden ? nil : "VIP", signature.isEmpty ? nil : signature]
            .compactMap { $0 }.joined(separator: "，")
    }
}

/// Signed-out header: accent badge icon, 登录账号 and its explanation.
private final class LibraryLoginCell: UITableViewCell {
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let icon = UIImageView(image: UIImage(systemName: "person.crop.circle.badge.plus",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 32)))
        icon.tintColor = NativeTheme.accent
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let title = UILabel()
        title.text = String(localized: "登录账号")
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        let subtitle = UILabel()
        subtitle.text = String(localized: "同步我喜欢的音乐、歌单与每日推荐")
        subtitle.font = .preferredFont(forTextStyle: .caption1)
        subtitle.adjustsFontForContentSizeCategory = true
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0
        let labels = UIStackView(arrangedSubviews: [title, subtitle])
        labels.axis = .vertical
        labels.spacing = 2
        let row = UIStackView(arrangedSubviews: [icon, labels])
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let guide = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor),
            row.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "\(title.text ?? "")，\(subtitle.text ?? "")"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The small outlined accent "VIP" tag (SwiftUI `VIPBadge`).
final class VIPBadgeView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.text = "VIP"
        label.font = .systemFont(ofSize: 8.5, weight: .bold)
        label.textColor = NativeTheme.accent
        addPinnedSubview(label, insets: UIEdgeInsets(top: 1, left: 4, bottom: 1, right: 4))
        layer.cornerRadius = 3
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = NativeTheme.accent.withAlphaComponent(0.8).cgColor
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The synced-login offers (「以…登录」) as a list row.
private final class LibrarySyncedLoginsCell: UITableViewCell {
    private let buttons = SyncedLoginButtonsView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        contentView.addPinnedSubview(buttons, to: contentView.layoutMarginsGuide)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
#endif
