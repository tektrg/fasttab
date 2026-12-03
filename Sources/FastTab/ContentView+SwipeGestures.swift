import SwiftUI
import AppKit
import IndieCommandBar
import IndieBrowserTabs

extension ContentView {
    func clearKeyboardSwipe() {
        keyboardSwipe.clear()
    }

    func resetPointerSwipe(animated: Bool) {
        if animated {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) { pointerSwipe.reset() }
        } else {
            pointerSwipe.reset()
        }
    }

    func clearPointerSwipeSuppression() {
        pointerSwipeSuppressionTask?.cancel()
        pointerSwipeSuppressionTask = nil
        pointerSwipe.liftSuppression()
    }

    /// The shared engine suppresses the rest of a confirmed gesture; this lifts
    /// it after 450 ms in case the gesture's end event never arrives.
    private func startPointerSwipeSuppressionTimer() {
        pointerSwipeSuppressionTask?.cancel()
        pointerSwipeSuppressionTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                pointerSwipe.liftSuppression()
                pointerSwipeSuppressionTask = nil
            }
        }
    }

    func handlePointerScrollSwipe(_ event: NSEvent) -> Bool {
        guard appState.isVisible else { return false }

        let ended = event.phase.contains(.ended) || event.momentumPhase.contains(.ended)
        let cancelled = event.phase.contains(.cancelled) || event.momentumPhase.contains(.cancelled)

        guard pointerSwipe.canTrack(isEnabled: env.isRowSwipeEnabled(), hoveredRowID: hoveredResultID) else {
            return handleViewFlick(event)
        }

        let step = pointerSwipe.track(
            deltaX: normalizedHorizontalScrollDelta(from: event),
            deltaY: CGFloat(event.scrollingDeltaY),
            ended: ended,
            cancelled: cancelled,
            hoveredRowID: hoveredResultID
        )
        switch step {
        case .passThrough:
            return false
        case .consumed:
            return true
        case .revealed:
            if !hasDiscoveredSwipe { hasDiscoveredSwipe = true }
            return true
        case .reset(let animated, let consumed):
            resetPointerSwipe(animated: animated)
            return consumed
        case .settle:
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) { pointerSwipe.settle() }
            return true
        case .confirm(let rowID, let edge):
            // The row as the active page draws it (Stack's sent links and
            // custom views aren't in `displayedResults`).
            guard let result = displayedItems.drawnResult(id: rowID) else {
                pointerSwipe.liftSuppression()
                resetPointerSwipe(animated: true)
                return true
            }
            startPointerSwipeSuppressionTimer()
            performSwipeAction(edge, on: result)
            return true
        case .suppressionLifted:
            clearPointerSwipeSuppression()
            return true
        }
    }

    /// Horizontal scroll with no row swipe in play flicks between views.
    private func handleViewFlick(_ event: NSEvent) -> Bool {
        let result = flickDetector.handleEvent(
            deltaX: normalizedHorizontalScrollDelta(from: event),
            deltaY: CGFloat(event.scrollingDeltaY),
            began: event.phase.contains(.began),
            touchEnded: event.phase.contains(.ended),
            momentumEnded: event.momentumPhase.contains(.ended),
            cancelled: event.phase.contains(.cancelled) || event.momentumPhase.contains(.cancelled),
            isMomentum: !event.momentumPhase.isEmpty,
            currentView: viewStore.activeView,
            orderedViews: viewStore.availableViews
        )
        if let nextView = result.target {
            viewStore.selectView(nextView)
        }
        return result.consumed
    }

    /// Fast Tab's perform hook for the shared swipe engine.
    func performSwipeAction(_ edge: CommandBarSwipeEdge, on result: BrowserSearchResult) {
        switch FastTabSwipeActions.kind(for: edge) {
        case .remove: performRemove(result)
        case .copyLink: performCopyLink(result)
        }
    }

    private func normalizedHorizontalScrollDelta(from event: NSEvent) -> CGFloat {
        let directionMultiplier: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        return -CGFloat(event.scrollingDeltaX) * directionMultiplier
    }

    func handleKeyboardSwipe(_ edge: CommandBarSwipeEdge) {
        let items = displayedItems
        guard items.indices.contains(appState.selectedIndex),
              let result = items[appState.selectedIndex].result else { return }

        if case .perform(let edge) = keyboardSwipe.step(for: edge, on: result.id) {
            performSwipeAction(edge, on: result)
            return
        }

        if !hasDiscoveredSwipe { hasDiscoveredSwipe = true }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            keyboardSwipe.reveal(edge, on: result.id)
        }
        isSearchFocused = false
    }

    func performCopyLink(_ result: BrowserSearchResult) {
        appState.browserService.copyLinkToClipboard(result)
        showToastAndDismiss(FastTabSwipeActions.copiedToastText)
    }

    /// ⋯ › Move Tab to New Window. Apple Events and Accessibility block, so the move runs off the main
    /// thread; the bar stays open until it ends, then hides (moved) or says why not.
    func performMoveToNewWindow(_ result: BrowserSearchResult) {
        guard let browser = FastTabMoveToNewWindow.browser(for: result) else { return }
        let profiles = FastTabMoveToNewWindow.profiles(for: result)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                BrowserTabDetacher.detach(browser: browser, window: result.windowIndex ?? 0, tab: result.tabIndex ?? 0,
                                          url: result.url, profiles: profiles, system: MacBrowserTabDetachSystem())
            }.value
            if let feedback = FastTabMoveToNewWindow.feedback(for: outcome, browserName: result.browserName) {
                showFeedback(feedback)
            } else {
                dismissCommandBar()
            }
        }
    }

    /// A Stack slot's copy action (⋯ › Copy URL, ⌘C): same toast as a result row.
    func performCopySlotURL(_ slot: OrderedTabSlot) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(slot.url, forType: .string)
        showToastAndDismiss(FastTabSwipeActions.copiedToastText)
    }

    /// Choreographed in three overlapping beats: the content keeps sliding
    /// in the swipe's direction (`SwipeableResultRow.contentOffset`), the
    /// checkmark already on screen follows a beat behind and zooms/fades
    /// (`RemovalConfirmationIcon`), and only then does the row actually leave
    /// the list — starting a little before the checkmark finishes so the
    /// rows below are already sliding up to close the gap while it's still
    /// fading, rather than everything happening in strict sequence.
    ///
    /// Not resetting the swipe-reveal state (`clearKeyboardSwipe`/
    /// `resetPointerSwipe`) until this final step is what lets the content's
    /// offset continue smoothly into the exit slide instead of snapping back
    /// to rest first. And starting `rowRemovalExit` in its own call — not
    /// bundled into the same transaction as removing the row from the data
    /// source — is what gives SwiftUI a real intermediate render to animate
    /// from; doing both at once would make the outgoing row's transition
    /// play from a snapshot taken *before* `rowRemovalExit` ever matched
    /// it, and the confirmation icon would never render.
    func performRemove(_ result: BrowserSearchResult) {
        let resultID = result.id
        // Restart the timer even for the same row, so a double click can't
        // end its exit slide early.
        closingResultTask?.cancel()
        if let pending = rowRemovalExit.begin(result) {
            rowRemovalExit.hide(pending.id, now: Date())
            appState.browserService.remove(pending)
        }
        closingResultTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                clearKeyboardSwipe()
                resetPointerSwipe(animated: false)
                // The row stays in its exited position (`rowRemovalExit`)
                // while it leaves the list. Clearing it here instead would
                // slide it back to rest before it vanished.
                // Matches the surface's own resize curve (ContentView's
                // `.animation(.easeOut(duration: 0.12), value: surfaceSize)`)
                // so the panel doesn't finish shrinking — clipping the list —
                // before the rows below the deleted one finish sliding up to
                // fill the gap.
                //
                // Hiding the row (here, in ContentView's own state) is what
                // takes it off the page inside this animation, on every page:
                // the service's change reaches the view a beat later, and a
                // custom view re-evaluates its list later still.
                withAnimation(.spring(response: 0.16, dampingFraction: 0.92)) {
                    rowRemovalExit.hide(resultID, now: Date())
                    appState.browserService.remove(result)
                }
            }
            // Let the collapse finish before releasing the row. It is hidden
            // by now, so the release can't slide it back; a close that really
            // failed shows the row again at rest once the hide runs out
            // (`RowRemovalExit.hideDuration`).
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                let stillListed = displayedItems.drawnResult(id: resultID) != nil
                rowRemovalExit.finish(resultID, stillListed: stillListed)
            }
            // When the hide runs out, redraw: a row whose close failed shows again.
            try? await Task.sleep(for: .seconds(RowRemovalExit.hideDuration))
            guard !Task.isCancelled else { return }
            await MainActor.run { _ = rowRemovalExit.expireHides(now: Date()) }
        }
    }

    func showToastAndDismiss(_ message: String) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
            toastMessage = message
        }

        toastDismissTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                appState.hideCommandBar()
                clearKeyboardSwipe()
                clearPointerSwipeSuppression()
                resetPointerSwipe(animated: false)
                withAnimation(.easeOut(duration: 0.16)) {
                    toastMessage = nil
                }
            }
        }
    }

    /// A success flashes as a toast; a failure stays in the persistent error notice (✕ / Esc).
    func showFeedback(_ feedback: FastTabRowFeedback) {
        switch feedback {
        case .toast(let message): showToast(message)
        case .error(let message): showErrorNotice(message)
        }
    }

    func showErrorNotice(_ message: String) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
            errorNotice.show(message)
        }
    }

    /// ✕ / Esc. False when none is showing, so Esc goes on to its other jobs.
    @discardableResult
    func dismissErrorNotice() -> Bool {
        guard errorNotice.notice != nil else { return false }
        withAnimation(.easeOut(duration: 0.16)) { _ = errorNotice.dismiss() }
        appState.errorNoticeFrameInWindow = nil
        return true
    }

    func showToast(_ message: String, duration: Duration = .milliseconds(1500)) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
            toastMessage = message
        }

        toastDismissTask = Task {
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.16)) {
                    toastMessage = nil
                }
            }
        }
    }
}
