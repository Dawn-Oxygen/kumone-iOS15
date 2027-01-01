#if os(iOS)
import Combine
import UIKit

/// What the search field suggests while typing (#238), shown as the search
/// controller's results: a link to open when the text holds one, whole
/// search terms, then matching songs, artists, albums and playlists in the
/// order the service suggests.
///
/// Uses a plain `UITableView` with manual Auto Layout cells to avoid the iOS 15
/// `UICollectionViewListCell` / `UIListContentConfiguration`
/// `_UISystemBackgroundView` "configuration != nil" crash.
final class SearchSuggestionsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    enum Selection {
        case link(String)
        case keyword(String)
        case song(Track)
        case artist(Int)
        case album(Int)
        case playlist(Int)
    }

    var onSelect: ((Selection) -> Void)?

    private enum Section: Hashable {
        case link, keywords
        case category(SearchSuggestions.Category)
    }

    private enum Item: Hashable {
        case link
        case keyword(String)
        case song(Int)
        case artist(Int)
        case album(Int)
        case playlist(Int)
    }

    private struct ListSection {
        let kind: Section
        var header: String?
        var rows: [Item]
    }

    private let model = SearchSuggestionsModel()
    private var bag = CancellableBag()
    private var text = ""
    private var tableView: UITableView!
    private var displaySections: [ListSection] = []
    private var songs: [Int: Track] = [:]
    private var artists: [Int: ArtistSummary] = [:]
    private var albums: [Int: AlbumSummary] = [:]
    private var playlists: [Int: PlaylistSummary] = [:]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        tableView = UITableView(frame: .zero, style: .plain)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyboardDismissMode = .onDrag
        tableView.backgroundColor = .systemBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 44
        tableView.accessibilityIdentifier = "searchSuggestions"
        tableView.register(SuggestionCell.self, forCellReuseIdentifier: "suggestion")
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        adoptContentScrollView(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        model.$suggestions
            .sinkOnMain { [weak self] _ in DispatchQueue.main.async { self?.applySnapshot() } }
            .store(in: &bag)
    }

    /// The field's text changed.
    func update(text: String) {
        self.text = text
        model.query = text
        if isViewLoaded { applySnapshot() }
    }

    // MARK: Data

    private static func title(of category: SearchSuggestions.Category) -> String {
        switch category {
        case .songs: return String(localized: "单曲")
        case .artists: return String(localized: "歌手")
        case .albums: return String(localized: "专辑")
        case .playlists: return String(localized: "歌单")
        }
    }

    private func applySnapshot() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            displaySections = []
            tableView.reloadData()
            return
        }
        var sections: [ListSection] = []
        if MusicLinkOpener.containsLink(text) {
            sections.append(ListSection(kind: .link, rows: [.link]))
        }
        // Suggestions answer the text they were asked for; older ones would
        // flash words the user no longer types.
        let suggestions = model.suggestionsQuery == typed ? model.suggestions : SearchSuggestions()
        var seen: Set<String> = []
        let keywords = ([typed] + suggestions.keywords).filter { seen.insert($0).inserted }.prefix(8)
        sections.append(ListSection(kind: .keywords, rows: keywords.map { Item.keyword($0) }))

        songs = [:]; artists = [:]; albums = [:]; playlists = [:]
        for category in suggestions.order {
            var items: [Item] = []
            switch category {
            case .songs:
                for track in suggestions.songs where songs[track.id] == nil {
                    songs[track.id] = track
                    items.append(.song(track.id))
                }
            case .artists:
                for artist in suggestions.artists where artists[artist.id] == nil {
                    artists[artist.id] = artist
                    items.append(.artist(artist.id))
                }
            case .albums:
                for album in suggestions.albums where albums[album.id] == nil {
                    albums[album.id] = album
                    items.append(.album(album.id))
                }
            case .playlists:
                for playlist in suggestions.playlists where playlists[playlist.id] == nil {
                    playlists[playlist.id] = playlist
                    items.append(.playlist(playlist.id))
                }
            }
            guard !items.isEmpty else { continue }
            sections.append(ListSection(kind: .category(category), header: Self.title(of: category), rows: items))
        }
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
        let cell = tableView.dequeueReusableCell(withIdentifier: "suggestion", for: indexPath) as! SuggestionCell
        guard displaySections.indices.contains(indexPath.section) else { return cell }
        let item = displaySections[indexPath.section].rows[indexPath.row]
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch item {
        case .link:
            cell.show(image: "link", imageTint: NativeTheme.accent, title: String(localized: "打开链接"),
                      subtitle: typed)
            cell.accessibilityIdentifier = "searchSuggestionLink"
        case .keyword(let keyword):
            let title = keyword == typed ? String(localized: "搜索“\(keyword)”") : keyword
            cell.show(image: "magnifyingglass", imageTint: .secondaryLabel, title: title, subtitle: nil)
            cell.accessibilityIdentifier = "searchSuggestionKeyword"
        case .song(let id):
            let track = songs[id]
            cell.show(image: "music.note", imageTint: .secondaryLabel, title: track?.name, subtitle: track?.artistNames)
            cell.accessibilityIdentifier = nil
        case .artist(let id):
            cell.show(image: "person", imageTint: .secondaryLabel, title: artists[id]?.name, subtitle: nil)
            cell.accessibilityIdentifier = nil
        case .album(let id):
            cell.show(image: "opticaldisc", imageTint: .secondaryLabel,
                      title: albums[id]?.name, subtitle: albums[id]?.artistName)
            cell.accessibilityIdentifier = nil
        case .playlist(let id):
            cell.show(image: "music.note.list", imageTint: .secondaryLabel, title: playlists[id]?.name, subtitle: nil)
            cell.accessibilityIdentifier = nil
        }
        return cell
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard displaySections.indices.contains(section) else { return nil }
        return displaySections[section].header
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard displaySections.indices.contains(indexPath.section) else { return }
        let item = displaySections[indexPath.section].rows[indexPath.row]
        let selection: Selection?
        switch item {
        case .link: selection = .link(text)
        case .keyword(let keyword): selection = .keyword(keyword)
        case .song(let id): selection = songs[id].map(Selection.song)
        case .artist(let id): selection = .artist(id)
        case .album(let id): selection = .album(id)
        case .playlist(let id): selection = .playlist(id)
        }
        if let selection { onSelect?(selection) }
    }
}

private final class SuggestionCell: UITableViewCell {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 1
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.numberOfLines = 1
        let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        labels.axis = .vertical
        labels.spacing = 1
        let row = UIStackView(arrangedSubviews: [iconView, labels])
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
            row.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(image: String, imageTint: UIColor, title: String?, subtitle: String?) {
        iconView.image = UIImage(systemName: image,
                                 withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
        iconView.tintColor = imageTint
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle == nil || subtitle?.isEmpty == true
    }
}
#endif
