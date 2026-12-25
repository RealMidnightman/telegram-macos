import Foundation
@_spi(LoomTools) import LoomUI
import PlatformServices
import XCTest
import ChatHistoryModel
import ChatInputPanel
import Postbox
import RichTextEditorViews
import RichTextEditorCore
import SwiftSignalKit
import TelegramCore
import TelegramContext
@testable import ChatUI

@available(macOS 12, *)
private final class PremiumArticleEditContext: MediaModeTestContext {
    override var isPremium: Bool { true }
}

@available(macOS 12, *)
private final class ArticleEditTransport {
    enum Outcome { case refused, applied, failed, empty }
    struct Request {
        let id: MessageId
        let text: String
        let attributes: [MessageAttribute]
        let respond: (Outcome) -> Void
    }
    var requests: [Request] = []
    func edit(_ id: MessageId, _ text: String, _ attributes: [MessageAttribute], _ schedule: OutgoingScheduleInfoMessageAttribute?) -> Signal<RequestEditMessageResult, RequestEditMessageError> {
        Signal { subscriber in
            self.requests.append(Request(id: id, text: text, attributes: attributes, respond: { outcome in
                switch outcome {
                case .refused: subscriber.putNext(.done(false)); subscriber.putCompletion()
                case .applied: subscriber.putNext(.done(true)); subscriber.putCompletion()
                case .failed: subscriber.putError(.restricted)
                case .empty: subscriber.putCompletion()
                }
            }))
            return ActionDisposable {}
        }
    }
}

@available(macOS 12, *)
extension ChatHistoryMediaModeTests {
    private func articleEditContext(_ body: (EditorSession, ChatInteraction, Message, ArticleEditTransport) throws -> Void) throws {
        let fixture = try sharedCardAccount()
        let context = PremiumArticleEditContext(account: fixture.account, accountManager: fixture.accountManager)
        let window = UITestBootstrap.window(size: CGSize(width: 560, height: 700), deferred: false)
        context.playbackWindow = window
        let page = InstantPage(blocks: [.heading(text: .plain("Article title"), level: 1), .paragraph(.plain("Original body"))], media: [:], isComplete: true, rtl: false, url: "", views: nil)
        let peerId = context.peerId
        let message = makeChatTestMessage(stableId: 271, id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 271), timestamp: 1_800_000_000, attributes: [RichTextMessageAttribute(instantPage: page, fullInstantPage: nil)])
        let interaction = ChatInteraction(chatLocation: .peer(peerId), context: context, mode: .history)
        interaction.update { $0.updatedInterfaceState { $0.withEditMessage(message) } }
        let oldHooks = ChatUIHooks.shared
        let transport = ArticleEditTransport()
        var hooks = oldHooks
        hooks.draftMessages = { _ in (
            load: { id in .single(id == message.id ? message : nil) },
            enqueue: { _, _ in XCTFail("An article edit must not enqueue a new message"); return .complete() },
            edit: transport.edit
        ) }
        ChatUIHooks.install(hooks)
        defer { ChatUIHooks.install(oldHooks) }
        let session = EditorSession(context: context, initialDocument: nil, initialDraft: richTextOutgoing(from: page), chat: interaction, editing: message)
        let view = session.editor.view
        window.mount(view)
        view.frame = CGRect(x: 0, y: 0, width: 420, height: 600)
        view.layoutSubtreeIfNeeded()
        session.handleAppear()
        view.layoutSubtreeIfNeeded()
        session.editor.moveCaretToEnd()
        session.editor.insertText(" revised")
        defer { session.close(); window.close() }
        try body(session, interaction, message, transport)
    }

    private func submitArticle(_ session: EditorSession, file: StaticString = #filePath, line: UInt = #line) {
        let (id, mode) = session.prepareDraft()
        XCTAssertGreaterThan(id, 0, file: file, line: line)
        XCTAssertEqual(mode, "direct", file: file, line: line)
        session.commitSend(snapshotId: id, mode: mode)
    }

    private func flushArticleMainQueue() {
        let drained = expectation(description: "Edit response delivered")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    func testArticleRejectionErrorAndEmptyCompletionKeepDraftAndPermitRetry() throws {
        try articleEditContext { session, interaction, message, transport in
            let edited = session.editor.outgoingBlocks()
            let expectedPage = try XCTUnwrap(richTextInstantPage(from: edited, media: [:]))
            for outcome in [ArticleEditTransport.Outcome.refused, .failed, .empty] {
                let count = transport.requests.count
                submitArticle(session)
                guard transport.requests.count == count + 1 else { return XCTFail("Article editor closed before successful reply") }
                let request = transport.requests[count]
                XCTAssertEqual(request.id, message.id)
                XCTAssertEqual(request.text, "")
                XCTAssertEqual(request.attributes.compactMap { ($0 as? RichTextMessageAttribute)?.instantPage.blocks }.first, expectedPage.blocks)
                let (duplicate, mode) = session.prepareDraft()
                session.commitSend(snapshotId: duplicate, mode: mode)
                XCTAssertEqual(transport.requests.count, count + 1, "No second request while pending")
                request.respond(outcome)
                flushArticleMainQueue()
                XCTAssertEqual(session.editor.outgoingBlocks(), edited)
                XCTAssertEqual(interaction.presentation.interfaceState.editState?.message.id, message.id)
                if case .refused = outcome {
                    guard session.prepareDraft().0 > 0 else {
                        return XCTFail("article-refusal: refused edit left the original session closed")
                    }
                }
            }
            let count = transport.requests.count
            submitArticle(session)
            guard transport.requests.count == count + 1 else { return XCTFail("Retry failed") }
            transport.requests[count].respond(.applied)
            flushArticleMainQueue()
            XCTAssertNil(interaction.presentation.interfaceState.editState)
            XCTAssertEqual(session.prepareDraft().0, 0, "A confirmed edit closes its own editor")
        }
    }

    func testArticlePreparedSnapshotCannotSubmitStaleEditorBlocks() throws {
        try articleEditContext { session, _, _, transport in
            let (id, mode) = session.prepareDraft()
            XCTAssertGreaterThan(id, 0)
            session.editor.insertText(" newer")
            session.commitSend(snapshotId: id, mode: mode)
            XCTAssertTrue(transport.requests.isEmpty, "Stale snapshot must not replace a newer document")
            let expected = try XCTUnwrap(richTextInstantPage(from: session.editor.outgoingBlocks(), media: [:]))
            submitArticle(session)
            guard let request = transport.requests.last else { return XCTFail() }
            XCTAssertEqual(request.attributes.compactMap { ($0 as? RichTextMessageAttribute)?.instantPage.blocks }.first, expected.blocks)
            request.respond(.applied)
            flushArticleMainQueue()
        }
    }

    func testArticleCancelBeforeReplyDoesNotClearReopenedEdit() throws {
        try articleEditContext { session, interaction, message, transport in
            submitArticle(session)
            guard let request = transport.requests.first else { return XCTFail() }
            session.cancel(discard: true)
            XCTAssertEqual(session.prepareDraft().0, 0)
            interaction.update { $0.updatedInterfaceState { $0.withEditMessage(message) } }
            request.respond(.applied)
            flushArticleMainQueue()
            XCTAssertEqual(interaction.presentation.interfaceState.editState?.message.id, message.id)
        }
    }

    func testArticleSuccessForOlderContentCannotDiscardTextTypedDuringRequest() throws {
        try articleEditContext { session, interaction, message, transport in
            submitArticle(session)
            guard let first = transport.requests.first else { return XCTFail() }
            session.editor.insertText(" newer text while pending")
            let newer = session.editor.outgoingBlocks()
            first.respond(.applied)
            flushArticleMainQueue()
            XCTAssertEqual(session.editor.outgoingBlocks(), newer)
            XCTAssertEqual(interaction.presentation.interfaceState.editState?.message.id, message.id)
            submitArticle(session)
            guard transport.requests.count == 2 else { return XCTFail("New text must be submit-able") }
            transport.requests[1].respond(.applied)
            flushArticleMainQueue()
            XCTAssertEqual(session.prepareDraft().0, 0)
        }
    }
}
