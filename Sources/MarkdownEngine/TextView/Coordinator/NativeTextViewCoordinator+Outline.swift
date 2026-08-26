//
//  NativeTextViewCoordinator+Outline.swift
//  MarkdownEngine
//

import Foundation

extension NativeTextViewCoordinator {
    func updateOutlineHandler(
        _ handler: ((MarkdownOutlineSnapshot) -> Void)?
    ) {
        let shouldReplay = onOutlineChange == nil && handler != nil
        onOutlineChange = handler
        if shouldReplay, let snapshot = outlinePublisher.snapshot {
            scheduleOutlineDelivery(snapshot)
        }
    }

    /// Publishes at most once per parsed version and document. The projection
    /// consumes the live parse's existing tokens; it never invokes a second
    /// Markdown parse from the host application or from this callback path.
    func publishOutlineIfNeeded(
        text: String,
        parsed: ParsedDocument
    ) {
        guard let documentID = documentId else { return }
        // NSTextView exposes partially composed IME text through `string`.
        // Wait until composition commits so embedders never render transient
        // pinyin/marked-text headings. Because the projected version is not
        // recorded here, the next cached parse after commit is still emitted.
        guard textView?.hasMarkedText() != true else { return }
        guard lastProjectedOutlineDocumentID != documentID
                || lastProjectedOutlineParsedVersion != parsed.version else {
            return
        }
        lastProjectedOutlineDocumentID = documentID
        lastProjectedOutlineParsedVersion = parsed.version

        let entries = MarkdownOutlineProjection.entries(
            in: text,
            tokens: parsed.tokens
        )
        guard let snapshot = outlinePublisher.update(
            documentID: documentID,
            entries: entries
        ) else {
            return
        }
        scheduleOutlineDelivery(snapshot)
        scheduleActiveOutlineUpdate()
    }

    private func scheduleOutlineDelivery(
        _ snapshot: MarkdownOutlineSnapshot
    ) {
        guard onOutlineChange != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.documentId == snapshot.documentID,
                  self.outlinePublisher.snapshot == snapshot else {
                return
            }
            self.onOutlineChange?(snapshot)
        }
    }
}
