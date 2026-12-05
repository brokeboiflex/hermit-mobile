#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// A new note for the Bible: a title and what to say. Save writes it as
/// `inbox/<title-in-kebab-case>.md`, its title the first line's heading
/// (`BibleInbox`), never over a note already there; the page goes back
/// once the computer has it. Back with something typed asks first.
final class BibleNoteViewController: UIViewController, UITextViewDelegate, UITextFieldDelegate {
    private let session: Session
    let titleField = UITextField()
    let bodyView = UITextView(usingTextLayoutManager: true)
    private let placeholder = UILabel()
    private let note = UILabel()
    private let divider = UIView()
    private var saving = false
    private var keyboardTop: CGFloat?
    private lazy var saveItem = UIBarButtonItem(title: Strings.Common.save, primaryAction: UIAction { [weak self] _ in self?.save() })
    private lazy var savingItem: UIBarButtonItem = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        return UIBarButtonItem(customView: spinner)
    }()

    init(session: Session) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
        title = Strings.Bible.newNote
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var noteTitle: String { (titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var dirty: Bool { !noteTitle.isEmpty || !bodyView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    override func viewDidLoad() {
        super.viewDidLoad()
        typealias Text = Strings.Bible
        view.backgroundColor = UIColor(Palette.surface)
        view.accessibilityIdentifier = "bible-note"
        note.text = Text.noteFooter
        note.font = UIFont.preferredFont(forTextStyle: .footnote)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = UIColor(Palette.textSecondary)
        note.numberOfLines = 0
        view.addSubview(note)
        titleField.font = Fonts.ui(.semiBold, size: 22)
        titleField.textColor = UIColor(Palette.text)
        titleField.tintColor = UIColor(Palette.textLink)
        titleField.attributedPlaceholder = NSAttributedString(string: Text.noteTitlePlaceholder, attributes: [.foregroundColor: UIColor(Palette.textSecondary)])
        titleField.returnKeyType = .next
        titleField.autocapitalizationType = .sentences
        titleField.accessibilityIdentifier = "bible-note-title"
        titleField.delegate = self
        titleField.addTarget(self, action: #selector(changed), for: .editingChanged)
        view.addSubview(titleField)
        divider.backgroundColor = UIColor(Palette.divider)
        view.addSubview(divider)
        bodyView.backgroundColor = .clear
        bodyView.font = Fonts.ui(.regular, size: 17)
        bodyView.textColor = UIColor(Palette.text)
        bodyView.tintColor = UIColor(Palette.textLink)
        bodyView.alwaysBounceVertical = true
        // Its foot is kept clear by hand (`BibleNoteLayout.bottomInset`).
        bodyView.contentInsetAdjustmentBehavior = .never
        bodyView.keyboardDismissMode = .interactive
        bodyView.textContainer.lineFragmentPadding = 0
        bodyView.accessibilityIdentifier = "bible-note-body"
        bodyView.delegate = self
        view.addSubview(bodyView)
        placeholder.text = Text.noteBodyPlaceholder
        placeholder.font = bodyView.font
        placeholder.textColor = UIColor(Palette.textSecondary)
        bodyView.addSubview(placeholder)
        saveItem.accessibilityIdentifier = "bible-note-save"
        navigationItem.backAction = UIAction { [weak self] _ in self?.leave() }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        update()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !dirty { titleField.becomeFirstResponder() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
    }

    @objc private func changed() { update() }

    func textViewDidChange(_ textView: UITextView) { update() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        bodyView.becomeFirstResponder()
        return false
    }

    private func update() {
        navigationItem.rightBarButtonItem = saving ? savingItem : saveItem
        saveItem.isEnabled = !noteTitle.isEmpty
        titleField.isEnabled = !saving
        bodyView.isEditable = !saving
        placeholder.isHidden = !bodyView.text.isEmpty
        // Swiping back would lose what was typed: Back asks instead.
        navigationController?.interactivePopGestureRecognizer?.isEnabled = !dirty
    }

    // MARK: Saving

    func save() {
        let title = noteTitle
        guard !saving, !title.isEmpty else { return }
        saving = true
        update()
        let name = BibleInbox.noteName(title)
        let text = BibleInbox.noteText(title: title, body: bodyView.text)
        let client = session.client
        let computer = session.computerName
        Task { [weak self] in
            do {
                _ = try await client.saveToBibleInbox(name, content: Data(text.utf8))
                guard let self else { return }
                Haptics.play(.renamed)
                navigationController?.popViewController(animated: true)
            } catch {
                guard let self else { return }
                saving = false
                update()
                Alerts.show(Strings.Bible.notSavedTitle, BibleViewController.message(error, name: name, computer: computer), on: self)
            }
        }
    }

    private func leave() {
        guard dirty, !saving else { navigationController?.popViewController(animated: true); return }
        typealias Text = Strings.Bible
        let alert = UIAlertController(title: Text.discardTitle, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Text.keepEditing, style: .cancel))
        alert.addAction(UIAlertAction(title: Text.discard, style: .destructive) { [weak self] _ in
            self?.navigationController?.popViewController(animated: true)
        })
        present(alert, animated: true)
    }

    // MARK: Layout

    @objc private func keyboardWillChange(_ note: Notification) {
        guard let screen = view.window?.screen,
              let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let local = view.convert(end, from: screen.coordinateSpace)
        keyboardTop = local.isEmpty ? nil : local.minY
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let layout = BibleNoteLayout(size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets), note: note.measurable,
                                     placeholder: placeholder.measurable, hairline: view.hairline, keyboardTop: keyboardTop)
        note.setLayoutFrame(layout.note)
        titleField.setLayoutFrame(layout.title)
        divider.frame = layout.divider
        bodyView.setLayoutFrame(layout.body)
        let text = UIEdgeInsets(top: layout.text.top, left: layout.text.left, bottom: layout.text.bottom, right: layout.text.right)
        if bodyView.textContainerInset != text { bodyView.textContainerInset = text }
        if bodyView.contentInset.bottom != layout.bottomInset {
            bodyView.contentInset.bottom = layout.bottomInset
            bodyView.verticalScrollIndicatorInsets.bottom = layout.bottomInset
        }
        placeholder.setLayoutFrame(layout.placeholder)
    }
}
#endif
