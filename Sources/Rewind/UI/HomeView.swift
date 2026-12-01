import AppKit
import Defaults
import SwiftUI

private struct HomeToast {
	enum Style {
		case preparing
		case uploading(Double)
		case success
		case failure
	}
	let id = UUID()
	var message: String
	var style: Style

	var isUploading: Bool {
		if case .uploading = style { return true }
		return false
	}
}

enum LibraryFilter: Hashable {
	case all
	case favorites
	case app(String?)
	case collection(UUID)
}

struct HomeView: View {
	@ObservedObject var appState: AppState
	@Default(.librarySort) private var sort
	@Default(.enabledUploadProviderIDs) private var enabledUploadProviderIDs

	@Environment(\.openWindow) private var openWindow
	@State private var filter: LibraryFilter? = .all
	@State private var selectedClipID: Clip.ID?
	@State private var searchText = ""
	@State private var collapsedDays: Set<Date> = []
	@State private var clipPendingDeletion: Clip?
	@State private var collectionPendingDeletion: ClipCollection?
	@State private var prompt: HomePrompt?
	@State private var errorMessage: String?
	@State private var toast: HomeToast?
	@State private var actionTask: Task<Void, Never>?

	private let columns = [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 16)]

	private struct AppFilterRow: Identifiable {
		let bundleID: String?
		let name: String
		var count: Int
		var id: String { bundleID ?? "other" }
	}

	private enum PromptKind {
		case renameClip(Clip)
		case newCollection(clip: Clip?)
		case renameCollection(ClipCollection)
	}

	private struct HomePrompt: Identifiable {
		let id = UUID()
		let kind: PromptKind
		var text: String
	}

	private var visibleClips: [Clip] {
		let clips = appState.clipLibrary.clips.filter(matchesFilter).sorted(by: sortsBefore)
		guard !searchText.isEmpty else { return clips }
		return clips.filter {
			$0.title.localizedCaseInsensitiveContains(searchText)
				|| ($0.app?.name.localizedCaseInsensitiveContains(searchText) ?? false)
		}
	}

	private var filterTitle: String {
		return switch filter ?? .all {
		case .all: "All clips"
		case .favorites: "Favorites"
		case let .app(bundleID): appRows.first { $0.bundleID == bundleID }?.name ?? "Other"
		case let .collection(id): appState.clipLibrary.collections.first { $0.id == id }?.name ?? "Collection"
		}
	}

	private var appRows: [AppFilterRow] {
		var rows: [String?: AppFilterRow] = [:]
		for clip in appState.clipLibrary.clips {
			let bundleID = clip.app?.bundleID
			if var row = rows[bundleID] {
				row.count += 1
				rows[bundleID] = row
			} else {
				rows[bundleID] = AppFilterRow(bundleID: bundleID, name: clip.app?.name ?? "Other", count: 1)
			}
		}
		return rows.values.sorted {
			if $0.count != $1.count { return $0.count > $1.count }
			return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
		}
	}

	var body: some View {
		splitView
		.navigationTitle(filterTitle)
		.navigationSubtitle(clipsCountTitle(visibleClips.count))
		.searchable(text: $searchText, placement: .toolbar, prompt: "Search clips")
		.toolbar { toolbarContent }
		.onChange(of: appState.clipLibrary.clips) { reconcileFilter() }
		.onChange(of: appState.clipLibrary.collections) { reconcileFilter() }
		.confirmationDialog(
			"Delete this clip?",
			isPresented: Binding(get: { clipPendingDeletion != nil }, set: { if !$0 { clipPendingDeletion = nil } }),
			titleVisibility: .visible,
			presenting: clipPendingDeletion
		) { clip in
			Button("Delete", role: .destructive) { delete(clip) }
			Button("Cancel", role: .cancel) {}
		} message: { _ in
			Text("This permanently deletes the clip from disk.")
		}
		.confirmationDialog(
			"Delete this collection?",
			isPresented: Binding(get: { collectionPendingDeletion != nil }, set: { if !$0 { collectionPendingDeletion = nil } }),
			titleVisibility: .visible,
			presenting: collectionPendingDeletion
		) { collection in
			Button("Delete", role: .destructive) {
				Task {
					do { try await appState.clipLibrary.deleteCollection(collection) }
					catch { errorMessage = error.localizedDescription }
				}
			}
			Button("Cancel", role: .cancel) {}
		} message: { _ in
			Text("The clips in it are kept.")
		}
		.alert(promptTitle, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
			TextField("Name", text: Binding(
				get: { prompt?.text ?? "" },
				set: { prompt?.text = $0 }
			))
			Button(promptButtonTitle) {
				if let prompt { submitPrompt(prompt) }
			}
			Button("Cancel", role: .cancel) {}
		}
		.alert("Couldn't complete", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
			Button("OK", role: .cancel) {}
		} message: {
			Text(errorMessage ?? "")
		}
	}

	private var splitView: some View {
		NavigationSplitView {
			sidebar
				.frame(minWidth: 190)
		} detail: {
			content
				.frame(minWidth: 500)
		}
	}

	private var sidebar: some View {
		List(selection: $filter) {
			SidebarRow(title: "All clips", systemImage: "square.grid.2x2", count: appState.clipLibrary.clips.count)
				.tag(LibraryFilter.all)
			SidebarRow(title: "Favorites", systemImage: "heart", count: appState.clipLibrary.clips.filter { $0.isFavorite }.count)
				.tag(LibraryFilter.favorites)

			if !appRows.isEmpty {
				Section("Apps") {
					ForEach(appRows) { row in
						HStack {
							if let bundleID = row.bundleID, let icon = AppIconProvider.shared.icon(forBundleID: bundleID) {
								Image(nsImage: icon)
									.resizable()
									.frame(width: 16, height: 16)
							} else {
								Image(systemName: "app.dashed")
									.frame(width: 16, height: 16)
							}
							Text(row.name)
							Spacer()
							Text("\(row.count)")
								.foregroundStyle(.secondary)
						}
						.tag(LibraryFilter.app(row.bundleID))
					}
				}
			}

			Section {
				if appState.clipLibrary.collections.isEmpty {
					Text("No collections yet")
						.foregroundStyle(.secondary)
						.selectionDisabled()
				}
				ForEach(appState.clipLibrary.collections) { collection in
					Label {
						HStack {
							Text(collection.name)
							Spacer()
							Text("\(count(in: collection))")
								.foregroundStyle(.secondary)
						}
					} icon: {
						Image(systemName: "rectangle.stack")
					}
					.tag(LibraryFilter.collection(collection.id))
					.contextMenu {
						Button("Rename…") {
							prompt = HomePrompt(kind: .renameCollection(collection), text: collection.name)
						}
						Button("Delete…") {
							collectionPendingDeletion = collection
						}
					}
				}
			} header: {
				Text("Collections")
					.accessibilityHidden(true)
					.overlay {
						Menu {
							newCollectionButton
						} label: {
							Color.clear.contentShape(Rectangle())
						}
						.menuStyle(.borderlessButton)
						.menuIndicator(.hidden)
						.accessibilityLabel("Collections")
					}
					.contentShape(Rectangle())
					.contextMenu { newCollectionButton }
			}
		}
	}

	private var newCollectionButton: some View {
		Button("New Collection…") {
			prompt = HomePrompt(kind: .newCollection(clip: nil), text: "")
		}
	}

	private var content: some View {
		ZStack(alignment: .bottom) {
			ScrollView {
				if visibleClips.isEmpty {
					Text(emptyMessage)
						.foregroundStyle(.secondary)
						.frame(maxWidth: .infinity)
						.padding(.top, 80)
				} else if sort == .longest || sort == .name {
					clipGrid(visibleClips)
						.padding()
				} else {
					LazyVStack(alignment: .leading, spacing: 24, pinnedViews: []) {
						ForEach(dayGroups, id: \.day) { group in
							VStack(alignment: .leading, spacing: 10) {
								dayHeader(group)
								if !collapsedDays.contains(group.day) {
									clipGrid(group.clips)
								}
							}
						}
					}
					.padding()
				}
			}
			if let toast {
				ToastView(toast: toast, cancel: toast.isUploading ? { actionTask?.cancel() } : nil)
					.padding(.bottom, 18)
					.transition(.move(edge: .bottom).combined(with: .opacity))
			}
		}
		.onDeleteCommand {
			if let clip = appState.clipLibrary.clips.first(where: { $0.id == selectedClipID }) {
				clipPendingDeletion = clip
			}
		}
	}

	private func clipGrid(_ clips: [Clip]) -> some View {
		LazyVGrid(columns: columns, spacing: 16) {
			ForEach(clips) { clip in
				HomeClipCard(
					clip: clip,
					selected: selectedClipID == clip.id,
					onFavorite: { appState.clipLibrary.toggleFavorite(clip: clip) }
				)
				.contentShape(Rectangle())
				.onTapGesture(count: 2) {
					NSApp.activate(ignoringOtherApps: true)
					openWindow(id: "clip", value: clip.id)
				}
				.simultaneousGesture(TapGesture().onEnded { selectedClipID = clip.id })
				.contextMenu { clipMenu(clip) }
			}
		}
	}

	@ViewBuilder
	private func clipMenu(_ clip: Clip) -> some View {
		Button("Open") {
			NSApp.activate(ignoringOtherApps: true)
			openWindow(id: "clip", value: clip.id)
		}
		Button("Rename…") {
			prompt = HomePrompt(kind: .renameClip(clip), text: clip.title)
		}
		Button(clip.isFavorite ? "Unfavorite" : "Favorite") {
			appState.clipLibrary.toggleFavorite(clip: clip)
		}
		Menu("Add to Collection") {
			ForEach(appState.clipLibrary.collections) { collection in
				Button {
					Task {
						do {
							_ = try await appState.clipLibrary.setClip(
								clip, in: collection, !clip.collectionIDs.contains(collection.id))
						} catch { errorMessage = error.localizedDescription }
					}
				} label: {
					if clip.collectionIDs.contains(collection.id) {
						Label(collection.name, systemImage: "checkmark")
					} else {
						Text(collection.name)
					}
				}
			}
			if !appState.clipLibrary.collections.isEmpty { Divider() }
			Button("New Collection…") {
				prompt = HomePrompt(kind: .newCollection(clip: clip), text: "")
			}
		}
		if case let .collection(id) = filter ?? .all,
		   let collection = appState.clipLibrary.collections.first(where: { $0.id == id }) {
			Button("Remove from \(collection.name)") {
				Task {
					do { _ = try await appState.clipLibrary.setClip(clip, in: collection, false) }
					catch { errorMessage = error.localizedDescription }
				}
			}
		}
		Divider()
		Button("Copy") { perform(.copy, on: clip) }
			.disabled(actionTask != nil)
		Button("Show in Finder") { perform(.showInFinder, on: clip) }
			.disabled(actionTask != nil)
		let providers = ClipUploadProvider.enabled(ids: enabledUploadProviderIDs)
		if !providers.isEmpty {
			Menu("Upload to") {
				ForEach(providers) { provider in
					Button(provider.displayName) { perform(.upload(provider), on: clip) }
						.disabled(actionTask != nil)
				}
			}
		}
		Divider()
		Button("Delete…", role: .destructive) {
			clipPendingDeletion = clip
		}
	}

	private func dayHeader(_ group: DayGroup) -> some View {
		Button {
			if collapsedDays.contains(group.day) {
				collapsedDays.remove(group.day)
			} else {
				collapsedDays.insert(group.day)
			}
		} label: {
			HStack(spacing: 6) {
				Image(systemName: "chevron.right")
					.font(.caption.weight(.semibold))
					.rotationEffect(.degrees(collapsedDays.contains(group.day) ? 0 : 90))
				Text(dayTitle(group.day))
					.font(.headline)
				Text(clipsCountTitle(group.clips.count))
					.font(.subheadline)
					.foregroundStyle(.secondary)
				Spacer()
			}
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
	}

	@ToolbarContentBuilder
	private var toolbarContent: some ToolbarContent {
		ToolbarItemGroup {
			Menu {
				Picker("Filter", selection: Binding(get: { filter ?? .all }, set: { filter = $0 })) {
					Text("All clips").tag(LibraryFilter.all)
					Text("Favorites").tag(LibraryFilter.favorites)
					if !appRows.isEmpty {
						Section("Apps") {
							ForEach(appRows) { row in
								Text(row.name).tag(LibraryFilter.app(row.bundleID))
							}
						}
					}
					if !appState.clipLibrary.collections.isEmpty {
						Section("Collections") {
							ForEach(appState.clipLibrary.collections) { collection in
								Text(collection.name).tag(LibraryFilter.collection(collection.id))
							}
						}
					}
				}
				.pickerStyle(.inline)
			} label: {
				Label("Filter", systemImage: "line.3.horizontal.decrease")
					.labelStyle(.iconOnly)
			}
			.menuIndicator(.hidden)
			.help("Filter clips")

			Menu {
				Picker("Sort", selection: $sort) {
					ForEach(LibrarySort.allCases) { option in
						Text(option.label).tag(option)
					}
				}
			} label: {
				Label("Sort", systemImage: "arrow.up.arrow.down")
			}
			.menuIndicator(.hidden)
			if sort == .newest || sort == .oldest {
				let isCollapsed = allVisibleDaysCollapsed
				let title = isCollapsed ? "Expand All" : "Collapse All"
				Button {
					if isCollapsed {
						collapsedDays.subtract(dayGroups.map(\.day))
					} else {
						collapsedDays.formUnion(dayGroups.map(\.day))
					}
				} label: {
					Label(title, systemImage: isCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
				}
				.labelStyle(.iconOnly)
				.help(title)
			}
		}
	}

	private struct DayGroup {
		let day: Date
		let clips: [Clip]
	}

	private var dayGroups: [DayGroup] {
		let grouped = Dictionary(grouping: visibleClips) { Calendar.current.startOfDay(for: $0.createdAt) }
		return grouped.keys.sorted(by: sort == .oldest ? (<) : (>)).map { day in
			DayGroup(day: day, clips: grouped[day] ?? [])
		}
	}

	private var allVisibleDaysCollapsed: Bool {
		!dayGroups.isEmpty && dayGroups.allSatisfy { collapsedDays.contains($0.day) }
	}

	private func matchesFilter(_ clip: Clip) -> Bool {
		return switch filter ?? .all {
		case .all: true
		case .favorites: clip.isFavorite
		case let .app(bundleID): clip.app?.bundleID == bundleID
		case let .collection(id): clip.collectionIDs.contains(id)
		}
	}

	private func sortsBefore(_ first: Clip, _ second: Clip) -> Bool {
		return switch sort {
		case .newest: first.createdAt > second.createdAt
		case .oldest: first.createdAt < second.createdAt
		case .longest:
			first.duration == second.duration ? first.createdAt > second.createdAt : first.duration > second.duration
		case .name:
			first.title.localizedCaseInsensitiveCompare(second.title) == .orderedAscending
		}
	}

	private func count(in collection: ClipCollection) -> Int {
		appState.clipLibrary.clips.filter { $0.collectionIDs.contains(collection.id) }.count
	}

	private func reconcileFilter() {
		switch filter ?? .all {
		case .all, .favorites:
			break
		case let .app(bundleID):
			if !appState.clipLibrary.clips.contains(where: { $0.app?.bundleID == bundleID }) {
				filter = .all
			}
		case let .collection(id):
			if !appState.clipLibrary.collections.contains(where: { $0.id == id }) {
				filter = .all
			}
		}
	}

	private var emptyMessage: String {
		if !searchText.isEmpty { return "No clips match “\(searchText)”." }
		return switch filter ?? .all {
		case .all: "No clips yet."
		case .favorites: "No favorites yet."
		case .collection: "No clips in this collection."
		case .app: "No clips yet."
		}
	}

	private func clipsCountTitle(_ count: Int) -> String {
		count == 1 ? "1 clip" : "\(count) clips"
	}

	private func dayTitle(_ day: Date) -> String {
		let calendar = Calendar.current
		if calendar.isDateInToday(day) { return "Today" }
		if calendar.isDateInYesterday(day) { return "Yesterday" }
		let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: Date())
		return day.formatted(sameYear
			? .dateTime.weekday(.wide).day().month(.wide)
			: .dateTime.weekday(.wide).day().month(.wide).year())
	}

	private func delete(_ clip: Clip) {
		if selectedClipID == clip.id { selectedClipID = nil }
		Task { await appState.clipLibrary.deleteClip(clip) }
		appState.clipWasDeleted(clip)
	}

	private var promptTitle: String {
		guard let prompt else { return "" }
		return switch prompt.kind {
		case .renameClip: "Rename Clip"
		case .newCollection: "New Collection"
		case .renameCollection: "Rename Collection"
		}
	}

	private var promptButtonTitle: String {
		guard let prompt else { return "OK" }
		if case .newCollection = prompt.kind { return "Create" }
		return "Rename"
	}

	private func submitPrompt(_ submitted: HomePrompt) {
		Task {
			do {
				switch submitted.kind {
				case let .renameClip(clip):
					_ = try await appState.clipLibrary.rename(clip, to: submitted.text)
				case let .newCollection(clip):
					let collection = try await appState.clipLibrary.createCollection(named: submitted.text)
					if let clip {
						_ = try await appState.clipLibrary.setClip(clip, in: collection, true)
					}
				case let .renameCollection(collection):
					try await appState.clipLibrary.renameCollection(collection, to: submitted.text)
				}
			} catch {
				errorMessage = error.localizedDescription
			}
		}
	}

	private enum ShareAction {
		case copy
		case showInFinder
		case upload(ClipUploadProvider)
	}

	private func perform(_ action: ShareAction, on clip: Clip) {
		guard actionTask == nil else { return }
		actionTask = Task { @MainActor in
			defer { actionTask = nil }
			let showToast = { (message: String, style: HomeToast.Style) in
				toast = HomeToast(message: message, style: style)
				return toast?.id
			}
			do {
				_ = showToast("Preparing clip…", .preparing)
				let url = try await appState.shareableFile(for: clip)
				try Task.checkCancellation()
				switch action {
				case .copy:
					NSPasteboard.general.clearContents()
					NSPasteboard.general.writeObjects([url as NSURL])
					let id = showToast("Copied", .success)
					hideToast(id, after: 2.5)
				case .showInFinder:
					NSWorkspace.shared.activateFileViewerSelecting([url])
					toast = nil
				case let .upload(provider):
					_ = showToast("Uploading 0%", .uploading(0))
					let link = try await ClipUploader.shared.upload(clipAt: url, provider: provider) { fraction in
						Task { @MainActor in
							guard toast?.isUploading == true else { return }
							toast?.message = "Uploading \(Int(fraction * 100))%"
							toast?.style = .uploading(fraction)
						}
					}
					try Task.checkCancellation()
					NSPasteboard.general.clearContents()
					NSPasteboard.general.setString(link.absoluteString, forType: .string)
					let id = showToast("Link copied", .success)
					hideToast(id, after: 2.5)
				}
			} catch is CancellationError {
				toast = nil
			} catch {
				let id = showToast(error.localizedDescription, .failure)
				hideToast(id, after: 5)
			}
		}
	}

	private func hideToast(_ id: UUID?, after seconds: TimeInterval) {
		guard let id else { return }
		Task { @MainActor in
			try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
			if toast?.id == id { toast = nil }
		}
	}
}

private struct SidebarRow: View {
	let title: String
	let systemImage: String
	let count: Int

	var body: some View {
		Label {
			HStack {
				Text(title)
				Spacer()
				Text("\(count)")
					.foregroundStyle(.secondary)
			}
		} icon: {
			Image(systemName: systemImage)
		}
	}
}

private struct HomeClipCard: View {
	let clip: Clip
	let selected: Bool
	let onFavorite: () -> Void
	@State private var thumbnail: NSImage?
	@State private var size: Int64?
	@State private var hovering = false

	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			ZStack(alignment: .bottomTrailing) {
				if let thumbnail {
					Image(nsImage: thumbnail)
						.resizable()
						.aspectRatio(contentMode: .fill)
						.frame(maxWidth: .infinity, maxHeight: .infinity)
						.clipped()
				} else {
					Color.black.opacity(0.1)
					Image(systemName: "video")
						.font(.largeTitle)
						.foregroundStyle(.secondary)
				}

				Text(durationText)
					.font(.caption.monospacedDigit())
					.foregroundStyle(.white)
					.padding(.horizontal, 6)
					.padding(.vertical, 2)
					.background(Capsule().fill(.black.opacity(0.6)))
					.padding(7)

				if clip.isFavorite || hovering {
					Button(action: onFavorite) {
						Image(systemName: clip.isFavorite ? "heart.fill" : "heart")
							.font(.callout)
							.foregroundStyle(clip.isFavorite ? .red : .white)
							.padding(6)
							.background(Circle().fill(.black.opacity(0.55)))
					}
					.buttonStyle(.plain)
					.padding(7)
					.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
				}
			}
			.aspectRatio(16 / 9, contentMode: .fit)
			.clipShape(RoundedRectangle(cornerRadius: 8))
			.overlay(
				RoundedRectangle(cornerRadius: 8)
					.stroke(selected ? Color.accentColor : .clear, lineWidth: 3)
			)
			.onHover { hovering = $0 }

			Text(clip.title)
				.font(.callout.weight(.semibold))
				.lineLimit(1)
				.help(clip.title)

			HStack(spacing: 4) {
				if let app = clip.app {
					if let icon = AppIconProvider.shared.icon(forBundleID: app.bundleID) {
						Image(nsImage: icon)
							.resizable()
							.frame(width: 14, height: 14)
					} else {
						Image(systemName: "app.dashed")
							.font(.caption2)
							.frame(width: 14, height: 14)
					}
					Text(app.name)
				}
				if clip.app != nil, size != nil { Text("•") }
				if let size {
					Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
				}
			}
			.font(.caption)
			.foregroundStyle(.secondary)
			.lineLimit(1)
		}
		.task(id: clip.url) {
			async let image = ClipThumbnailCache.shared.thumbnail(for: clip)
			async let bytes = ClipSizeCache.shared.size(for: clip.url)
			if !Task.isCancelled {
				thumbnail = await image
				size = await bytes
			}
		}
	}

	private var durationText: String {
		let seconds = max(0, Int(clip.duration.rounded()))
		return String(format: "%d:%02d", seconds / 60, seconds % 60)
	}
}

private struct ToastView: View {
	let toast: HomeToast
	let cancel: (() -> Void)?

	var body: some View {
		HStack(spacing: 10) {
			switch toast.style {
			case .preparing:
				ProgressView()
					.controlSize(.small)
			case .uploading:
				ProgressView()
					.controlSize(.small)
			case .success:
				Image(systemName: "checkmark.circle.fill")
					.foregroundStyle(.green)
			case .failure:
				Image(systemName: "exclamationmark.triangle.fill")
					.foregroundStyle(.orange)
			}
			Text(toast.message)
				.font(.callout)
			if let cancel {
				Button("Cancel", action: cancel)
					.controlSize(.small)
			}
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 9)
		.background(Capsule().fill(.regularMaterial))
		.shadow(radius: 4)
	}
}
