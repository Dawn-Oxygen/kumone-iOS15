#if os(iOS)
import Combine
import UIKit

// `SettingsListController`: an inset-grouped `UITableView` list built
// from plain row descriptions, the UIKit counterpart of a SwiftUI grouped
// `Form`. Subclasses return their sections from `makeSections()` and call
// `setNeedsRowsUpdate()` whenever state they show changes.
//
// Rows use plain `UITableViewCell` subclasses with manual Auto Layout. We
// deliberately avoid `UICollectionViewCompositionalLayout.list`,
// `UICollectionViewListCell`, `UIListContentConfiguration` and
// `UIBackgroundConfiguration`: on iOS 15 those create a `_UISystemBackgroundView`
// that receives a nil configuration during layout and asserts
// "configuration != nil" (_UISystemBackgroundView.m:221). Plain table cells
// never touch that code path.

/// One row of a settings list.
struct SettingsRow {
    enum Kind {
        /// A switch on the trailing edge.
        case toggle(isOn: Bool, action: (Bool) -> Void)
        /// A pull-down menu showing the selected option's title.
        case menu(value: String, options: [SettingsMenuOption])
        /// A tappable row with a disclosure chevron.
        case navigation(value: String?, action: () -> Void)
        /// A tappable text row (`role` colours it), optionally busy.
        case button(destructive: Bool, busy: Bool, action: () -> Void)
        /// Title on the leading edge, value on the trailing edge.
        case value(String)
        /// A secondary caption row (`.font(.caption)` text in a Form).
        case caption(color: UIColor)
        /// A custom view (sliders, previews, bars). `make` builds the view
        /// once per cell; `update` refreshes it in place.
        case custom(reuseKey: String, make: () -> UIView, update: (UIView) -> Void)
    }

    let id: String
    var title: String
    var subtitle: String?
    var subtitleColor: UIColor = .secondaryLabel
    var image: String?
    var imageTint: UIColor?
    var titleColor: UIColor?
    var isEnabled = true
    var kind: Kind
    /// Swipe-to-delete action (custom sources).
    var deleteAction: (() -> Void)?
    /// Shows a drag handle; the list's `didReorder` decides what it means.
    var reorderable = false
    /// Tapping the row (outside its control) runs this; toggle rows then
    /// also show an ⓘ detail button.
    var tapAction: (() -> Void)?
    /// A `.button` row that opens this menu instead of running its action
    /// (导入音源's 从文件/链接/粘贴), looking like any other button row.
    var menu: UIMenu?
    /// No cell background or separator (the version footer).
    var plainBackground = false
    var accessibilityIdentifier: String?
    var accessibilityValue: String?
    /// Anything else the row shows that is not in its title/subtitle/kind
    /// values (e.g. a custom view's state), so changes reconfigure it.
    var extraSignature: String = ""

    init(id: String, title: String, subtitle: String? = nil, kind: Kind) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
    }

    /// What the row displays; a change reconfigures the cell.
    var signature: String {
        var parts = [title, subtitle ?? "", image ?? "", "\(isEnabled)", "\(reorderable)", "\(tapAction != nil)", "\(menu != nil)",
                     "\(subtitleColor.hashValue)", "\(titleColor?.hashValue ?? 0)",
                     accessibilityValue ?? "", extraSignature]
        switch kind {
        case .toggle(let isOn, _): parts.append("t\(isOn)")
        case .menu(let value, let options):
            parts.append("m\(value)|" + options.map { "\($0.title)\($0.isSelected)" }.joined(separator: ","))
        case .navigation(let value, _): parts.append("n\(value ?? "")")
        case .button(let destructive, let busy, _): parts.append("b\(destructive)\(busy)")
        case .value(let value): parts.append("v\(value)")
        case .caption(let color): parts.append("c\(color.hashValue)")
        case .custom(let key, _, _): parts.append("x\(key)")
        }
        return parts.joined(separator: "\u{1}")
    }

    var isSelectable: Bool {
        if menu != nil { return false } // the row's own button takes the tap
        if tapAction != nil { return true }
        guard isEnabled else { return false }
        switch kind {
        case .navigation, .button: return true
        default: return false
        }
    }
}

struct SettingsMenuOption {
    let title: String
    let isSelected: Bool
    let action: () -> Void
}

struct SettingsSection {
    let id: String
    var header: String?
    var footer: String?
    var rows: [SettingsRow]
}

class SettingsListController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private(set) var tableView: UITableView!
    private var sections: [SettingsSection] = []
    private var rowsByID: [String: SettingsRow] = [:]
    private var signatures: [String: String] = [:]
    private var updateScheduled = false
    var bag = CancellableBag()

    /// Subclasses build the list here.
    func makeSections() -> [SettingsSection] { [] }

    /// Called after the user dragged a reorderable row from `from` to `to`
    /// (offsets within `section`).
    func didReorder(section: String, from: Int, to: Int) {}

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView = UITableView(frame: view.bounds, style: .insetGrouped)
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyboardDismissMode = .onDrag
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 44
        tableView.register(SettingsPlainCell.self, forCellReuseIdentifier: "plain")
        tableView.register(SettingsToggleCell.self, forCellReuseIdentifier: "toggle")
        tableView.register(SettingsMenuCell.self, forCellReuseIdentifier: "menu")
        tableView.register(SettingsCustomCell.self, forCellReuseIdentifier: "custom")
        tableView.register(SettingsMenuButtonCell.self, forCellReuseIdentifier: "menuButton")
        view.addSubview(tableView)
        adoptContentScrollView(tableView)
        CrashTrace.record("\(type(of: self)) viewDidLoad")
        applyRows()
    }

    /// Coalesces to one rebuild per main-queue turn.
    func setNeedsRowsUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            updateScheduled = false
            applyRows()
        }
    }

    func row(withID id: String) -> SettingsRow? { rowsByID[id] }

    #if DEBUG
    func debugIndexPath(for id: String) -> IndexPath? { indexPath(forRowID: id) }
    #endif

    private func indexPath(forRowID id: String) -> IndexPath? {
        for (s, section) in sections.enumerated() {
            if let r = section.rows.firstIndex(where: { $0.id == id }) {
                return IndexPath(row: r, section: s)
            }
        }
        return nil
    }

    private func row(at indexPath: IndexPath) -> SettingsRow? {
        guard sections.indices.contains(indexPath.section) else { return nil }
        let rows = sections[indexPath.section].rows
        guard rows.indices.contains(indexPath.row) else { return nil }
        return rows[indexPath.row]
    }

    private func applyRows() {
        let newSections = makeSections()
        var newRows: [String: SettingsRow] = [:]
        for section in newSections {
            for row in section.rows { newRows[row.id] = row }
        }
        let newSignatures = newRows.mapValues(\.signature)
        let oldSignature = signatures
        let oldStructure = sections.map { ($0.id, $0.rows.map(\.id)) }
        let newStructure = newSections.map { ($0.id, $0.rows.map(\.id)) }
        let structureChanged = oldStructure.map(\.0) != newStructure.map(\.0)
            || oldStructure.map(\.1) != newStructure.map(\.1)

        sections = newSections
        rowsByID = newRows
        signatures = newSignatures

        // Any structural change reloads once (rare). Otherwise refresh only
        // the rows whose displayed content changed, so a slider tick or a
        // toggle keeps its cell and animation.
        if structureChanged || view.window == nil {
            CrashTrace.record("\(type(of: self)) reloadData sections=\(sections.count)")
            tableView.reloadData()
            return
        }
        var changed: [IndexPath] = []
        for (s, section) in sections.enumerated() {
            for (r, row) in section.rows.enumerated() {
                if let before = oldSignature[row.id], before != row.signature {
                    changed.append(IndexPath(row: r, section: s))
                }
            }
        }
        // A switch the user flipped whose setting did not follow.
        for cell in tableView.visibleCells {
            guard let toggle = cell as? SettingsToggleCell,
                  let ip = tableView.indexPath(for: cell),
                  case .toggle(let isOn, _)? = row(at: ip)?.kind,
                  toggle.isOn != isOn else { continue }
            if !changed.contains(ip) { changed.append(ip) }
        }
        if !changed.isEmpty {
            tableView.reloadRows(at: changed, with: .none)
        }
    }

    // MARK: UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard sections.indices.contains(section) else { return 0 }
        return sections[section].rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let row = row(at: indexPath) else {
            CrashTrace.record("cellForRow nil row \(indexPath)")
            return UITableViewCell(style: .default, reuseIdentifier: nil)
        }
        CrashTrace.record("cellForRow \(indexPath) id=\(row.id) kind=\(kindTag(row.kind)) menu=\(row.menu != nil)")
        let cell: UITableViewCell
        if row.menu != nil {
            let c = tableView.dequeueReusableCell(withIdentifier: "menuButton", for: indexPath) as! SettingsMenuButtonCell
            c.configure(row)
            cell = c
        } else {
            switch row.kind {
            case .toggle:
                let c = tableView.dequeueReusableCell(withIdentifier: "toggle", for: indexPath) as! SettingsToggleCell
                c.configure(row)
                c.onToggled = { [weak self] in self?.setNeedsRowsUpdate() }
                cell = c
            case .menu:
                let c = tableView.dequeueReusableCell(withIdentifier: "menu", for: indexPath) as! SettingsMenuCell
                c.configure(row)
                cell = c
            case .custom:
                let c = tableView.dequeueReusableCell(withIdentifier: "custom", for: indexPath) as! SettingsCustomCell
                c.configure(row)
                cell = c
            default:
                let c = tableView.dequeueReusableCell(withIdentifier: "plain", for: indexPath) as! SettingsPlainCell
                c.configure(row)
                cell = c
            }
        }
        cell.selectionStyle = row.isSelectable ? .default : .none
        return cell
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard sections.indices.contains(section) else { return nil }
        CrashTrace.record("header section \(section) \(sections[section].id)")
        return sections[section].header
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard sections.indices.contains(section) else { return nil }
        CrashTrace.record("footer section \(section) \(sections[section].id)")
        return sections[section].footer
    }

    private func kindTag(_ kind: SettingsRow.Kind) -> String {
        switch kind {
        case .toggle: return "toggle"
        case .menu: return "menu"
        case .navigation: return "navigation"
        case .button: return "button"
        case .value: return "value"
        case .caption: return "caption"
        case .custom(let key, _, _): return "custom(\(key))"
        }
    }

    func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        row(at: indexPath)?.reorderable ?? false
    }

    func tableView(_ tableView: UITableView,
                   targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
                   toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        guard sections.indices.contains(sourceIndexPath.section) else { return sourceIndexPath }
        let rows = sections[sourceIndexPath.section].rows
        let reorderable = rows.indices.filter { rows[$0].reorderable }
        guard let first = reorderable.first, let last = reorderable.last else { return sourceIndexPath }
        guard proposedDestinationIndexPath.section == sourceIndexPath.section else {
            return IndexPath(row: proposedDestinationIndexPath.section < sourceIndexPath.section ? first : last,
                             section: sourceIndexPath.section)
        }
        return IndexPath(row: min(max(proposedDestinationIndexPath.row, first), last),
                         section: sourceIndexPath.section)
    }

    func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath,
                   to destinationIndexPath: IndexPath) {
        guard sourceIndexPath.section == destinationIndexPath.section,
              sections.indices.contains(sourceIndexPath.section) else { return }
        didReorder(section: sections[sourceIndexPath.section].id,
                   from: sourceIndexPath.row, to: destinationIndexPath.row)
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        row(at: indexPath)?.isSelectable ?? false
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let row = row(at: indexPath) else { return }
        if let tap = row.tapAction { tap(); return }
        guard row.isEnabled else { return }
        switch row.kind {
        case .navigation(_, let action): action()
        case .button(_, let busy, let action): if !busy { action() }
        default: break
        }
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let delete = row(at: indexPath)?.deleteAction else { return nil }
        let action = UIContextualAction(style: .destructive, title: String(localized: "删除")) { _, _, done in
            delete()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [action])
    }
}

// MARK: - Cells (manual Auto Layout, no contentConfiguration / backgroundConfiguration)

/// Shared manual row layout: optional icon, title, optional subtitle, optional trailing value.
class SettingsPlainCell: UITableViewCell {
    let iconView = UIImageView()
    let titleLabel = UILabel()
    let subtitleLabel = UILabel()
    let valueLabel = UILabel()
    private var iconWidth: NSLayoutConstraint!
    private var spinner: UIActivityIndicatorView?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.numberOfLines = 0
        subtitleLabel.adjustsFontForContentSizeCategory = true
        valueLabel.numberOfLines = 1
        valueLabel.textAlignment = .right
        valueLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        valueLabel.adjustsFontForContentSizeCategory = true

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        let row = UIStackView(arrangedSubviews: [iconView, textStack, valueLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let guide = contentView.layoutMarginsGuide
        iconWidth = iconView.widthAnchor.constraint(equalToConstant: 24)
        NSLayoutConstraint.activate([
            iconWidth,
            iconView.heightAnchor.constraint(equalToConstant: 24),
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            row.topAnchor.constraint(equalTo: guide.topAnchor, constant: 2),
            row.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: SettingsRow) {
        switch row.kind {
        case .button(let destructive, _, _):
            titleLabel.textColor = row.isEnabled
                ? (row.titleColor ?? (destructive ? .systemRed : NativeTheme.accent)) : .tertiaryLabel
        case .caption(let color):
            titleLabel.textColor = color
        default:
            titleLabel.textColor = row.titleColor ?? .label
        }
        titleLabel.text = row.title
        titleLabel.font = .preferredFont(forTextStyle: row.kind.isCaption ? .caption1 : .body)

        if let symbol = row.image {
            iconView.image = UIImage(systemName: symbol)
            let tint = row.imageTint ?? NativeTheme.accent
            iconView.tintColor = row.isEnabled ? tint : .tertiaryLabel
            iconView.isHidden = false
            iconWidth.isActive = true
        } else {
            iconView.image = nil
            iconView.isHidden = true
            iconWidth.isActive = false
        }

        if let subtitle = row.subtitle, !subtitle.isEmpty {
            subtitleLabel.text = subtitle
            subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
            subtitleLabel.textColor = row.subtitleColor
            subtitleLabel.isHidden = false
        } else {
            subtitleLabel.text = nil
            subtitleLabel.isHidden = true
        }

        valueLabel.text = nil
        valueLabel.font = .preferredFont(forTextStyle: .body)
        valueLabel.textColor = .secondaryLabel
        accessoryType = .none
        setAccessoryView(nil)
        spinner?.stopAnimating()
        spinner = nil
        contentView.alpha = (!row.isEnabled && row.kind.isNavigation) ? 0.5 : 1

        switch row.kind {
        case .navigation(let value, _):
            valueLabel.text = value
            accessoryType = .disclosureIndicator
        case .button(_, let busy, _):
            if busy {
                let indicator = UIActivityIndicatorView(style: .medium)
                indicator.startAnimating()
                spinner = indicator
                setAccessoryView(indicator)
            }
        case .value(let value):
            valueLabel.text = value
            valueLabel.font = .monospacedDigitSystemFont(
                ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
        default:
            break
        }

        backgroundColor = row.plainBackground ? .clear : .secondarySystemGroupedBackground
        accessibilityIdentifier = row.accessibilityIdentifier
        accessibilityValue = row.accessibilityValue
        accessibilityTraits = row.isSelectable ? .button : .staticText
    }

    func setAccessoryView(_ view: UIView?) { accessoryView = view }
}

private extension SettingsRow.Kind {
    var isCaption: Bool {
        if case .caption = self { return true }
        return false
    }
    var isNavigation: Bool {
        if case .navigation = self { return true }
        return false
    }
}

/// A row with a persistent `UISwitch`, so toggling animates instead of the
/// switch being replaced on reconfigure.
final class SettingsToggleCell: SettingsPlainCell {
    private let toggle = UISwitch()
    private var action: ((Bool) -> Void)?
    /// Lets the list re-check the switch against the model after a flip
    /// (a setting that refuses or changes asynchronously snaps back).
    var onToggled: (() -> Void)?
    var isOn: Bool { toggle.isOn }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        toggle.onTintColor = NativeTheme.accent
        toggle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            action?(toggle.isOn)
            onToggled?()
        }, for: .valueChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func configure(_ row: SettingsRow) {
        guard case .toggle(let isOn, let toggleAction) = row.kind else { return }
        action = toggleAction
        super.configure(row)
        if toggle.isOn != isOn { toggle.setOn(isOn, animated: window != nil) }
        toggle.isEnabled = row.isEnabled
        toggle.accessibilityLabel = row.title
        toggle.accessibilityHint = row.subtitle
        if let tap = row.tapAction, #available(iOS 15.4, *) {
            let info = UIButton(type: .detailDisclosure)
            info.addAction(UIAction { _ in tap() }, for: .touchUpInside)
            let stack = UIStackView(arrangedSubviews: [info, toggle])
            stack.axis = .horizontal
            stack.spacing = 6
            setAccessoryView(stack)
        } else {
            setAccessoryView(toggle)
        }
    }
}

/// A row whose trailing button opens a menu of options (a SwiftUI `Picker`
/// in a Form: the selected value with up/down chevrons).
/// Built with manual labels and a clear `UIButton(type: .custom)` — no
/// `UIButton.Configuration` / `configurationUpdateHandler`, which on iOS 15
/// create a `_UISystemBackgroundView` that asserts `configuration != nil`
/// during layout when scrolling.
final class SettingsMenuCell: SettingsPlainCell {
    private let button = UIButton(type: .custom)
    private let menuValueLabel = UILabel()
    private let chevronView = UIImageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        button.showsMenuAsPrimaryAction = true
        menuValueLabel.font = .preferredFont(forTextStyle: .body)
        menuValueLabel.textColor = .secondaryLabel
        menuValueLabel.adjustsFontForContentSizeCategory = true
        menuValueLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        chevronView.image = UIImage(systemName: "chevron.up.chevron.down",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        chevronView.tintColor = .secondaryLabel
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
        let trailing = UIStackView(arrangedSubviews: [menuValueLabel, chevronView])
        trailing.axis = .horizontal
        trailing.spacing = 5
        trailing.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(trailing)
        let guide = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            trailing.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            trailing.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            menuValueLabel.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.45),
        ])
        // A clear full-row button presents the menu; it carries no
        // configuration, so UIKit never allocates a _UISystemBackgroundView.
        button.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: contentView.topAnchor),
            button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            button.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func configure(_ row: SettingsRow) {
        guard case .menu(let value, let options) = row.kind else { return }
        super.configure(row)
        menuValueLabel.text = value
        button.isEnabled = row.isEnabled
        button.menu = UIMenu(children: options.map { option in
            UIAction(title: option.title, state: option.isSelected ? .on : .off) { _ in option.action() }
        })
        button.accessibilityLabel = row.title
        button.accessibilityValue = value
        contentView.bringSubviewToFront(button)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.bringSubviewToFront(button)
    }

    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    override var accessibilityElements: [Any]? {
        get { [button] }
        set {}
    }
}

/// A `.button` row that opens `row.menu`: the plain button-row look, with a
/// clear full-row button on top that presents the menu from the row.
final class SettingsMenuButtonCell: SettingsPlainCell {
    private let button = UIButton(type: .custom)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        button.showsMenuAsPrimaryAction = true
        button.addTarget(self, action: #selector(pressDown), for: .touchDown)
        button.addTarget(self, action: #selector(pressUp), for: .touchUpInside)
        button.addTarget(self, action: #selector(pressUp), for: .touchDragExit)
        contentView.addPinnedSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressDown() { isHighlighted = true }
    @objc private func pressUp() { isHighlighted = false }

    override func configure(_ row: SettingsRow) {
        super.configure(row)
        button.menu = row.menu
        button.isEnabled = row.isEnabled
        button.accessibilityLabel = row.title
        button.accessibilityIdentifier = row.accessibilityIdentifier
        accessibilityIdentifier = nil
        contentView.bringSubviewToFront(button)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.bringSubviewToFront(button)
    }

    // The button, not the cell, is what VoiceOver and UI tests reach, so
    // activating it opens the menu.
    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    override var accessibilityElements: [Any]? {
        get { [button] }
        set {}
    }
}

/// Hosts a row's custom view, built once per reuse key.
final class SettingsCustomCell: UITableViewCell {
    private var hosted: UIView?
    private var reuseKey: String?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: SettingsRow) {
        guard case .custom(let key, let make, let update) = row.kind else { return }
        if reuseKey != key || hosted == nil {
            hosted?.removeFromSuperview()
            let view = make()
            contentView.addPinnedSubview(view, to: contentView.layoutMarginsGuide)
            hosted = view
            reuseKey = key
        }
        if let hosted { update(hosted) }
        backgroundColor = row.plainBackground ? .clear : .secondarySystemGroupedBackground
        accessibilityIdentifier = row.accessibilityIdentifier
    }
}
#endif
