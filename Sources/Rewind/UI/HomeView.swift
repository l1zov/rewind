import AVKit
import Defaults
import SwiftUI

struct HomeView: View {
	private enum Category: String, CaseIterable {
		case clips = "Clips"
		case drafts = "Drafts"
		case favorites = "Favorites"

		var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

		var icon: String {
			switch self {
			case .clips: "square.grid.2x2"
			case .drafts: "doc"
			case .favorites: "heart"
			}
		}

		var emptyMessage: LocalizedStringKey {
			switch self {
			case .clips: "No clips yet."
			case .drafts: "No drafts yet."
			case .favorites: "No favorites yet."
			}
		}

		func includes(_ clip: Clip) -> Bool {
			switch self {
			case .clips: clip.kind == .file
			case .drafts: clip.kind == .draft
			case .favorites: clip.isFavorite
			}
		}
	}

	@ObservedObject var appState: AppState
	@State private var selectedClipID: Clip.ID?
	@State private var selectedCategory: Category? = .clips

	private let columns = [GridItem(.adaptive(minimum: 160, maximum: 240), spacing: 16)]

	private var category: Category { selectedCategory ?? .clips }

	private var selectedClip: Clip? {
		guard let selectedClipID else { return nil }
		return appState.clipLibrary.clips.first { $0.id == selectedClipID }
	}

	var body: some View {
		let filteredClips = appState.clipLibrary.clips.filter(category.includes)

		NavigationSplitView {
			List(selection: $selectedCategory) {
				ForEach(Category.allCases, id: \.self) { category in
					NavigationLink(value: category) {
						Label(category.title, systemImage: category.icon)
					}
				}
			}
			.navigationTitle("Library")
			.frame(minWidth: 150)
		} content: {
			ScrollView {
				if filteredClips.isEmpty {
					Text(category.emptyMessage)
						.foregroundStyle(.secondary)
						.padding()
				} else {
					LazyVGrid(columns: columns, spacing: 16) {
						ForEach(filteredClips) { clip in
							Button {
								selectedClipID = clip.id
							} label: {
								ClipCard(clip: clip, onFavorite: {
									appState.clipLibrary.toggleFavorite(clip: clip)
								}, onDelete: {
									if selectedClipID == clip.id {
										selectedClipID = nil
									}
									Task { await appState.clipLibrary.deleteClip(clip) }
									appState.clipWasDeleted(clip)
								})
								.overlay(
									RoundedRectangle(cornerRadius: 8)
										.stroke(selectedClipID == clip.id ? Color.accentColor : Color.clear, lineWidth: 3)
								)
							}
							.buttonStyle(.plain)
						}
					}
					.padding()
				}
			}
			.navigationTitle(category.title)
			.frame(minWidth: 300)
		} detail: {
			if let clip = selectedClip {
				TrimEditorView(clip: clip, appState: appState)
					.id(clip.id)
			} else {
				Text(category == .drafts ? "Select a draft to view and edit." : "Select a clip to view and edit.")
					.foregroundStyle(.secondary)
			}
		}
		.onChange(of: category) {
			if let selectedClip, !category.includes(selectedClip) {
				selectedClipID = nil
			}
		}
		.onChange(of: selectedClip?.kind) { previousKind, kind in
			if category == .drafts, previousKind == .draft, kind == .file {
				selectedCategory = .clips
			}
		}
		.onChange(of: appState.clipToOpen?.id) {
			openRequestedClip()
		}
		.onAppear {
			openRequestedClip()
		}
	}

	private func openRequestedClip() {
		guard let clip = appState.clipToOpen else { return }
		let currentClip = appState.clipLibrary.clips.first { $0.id == clip.id } ?? clip
		selectedCategory = currentClip.kind == .draft ? .drafts : .clips
		selectedClipID = clip.id
		appState.clipToOpen = nil
	}
}

struct ClipCard: View {
	let clip: Clip
	let onFavorite: () -> Void
	let onDelete: () -> Void
	@State private var thumbnail: NSImage?
	@State private var showDeleteConfirmation = false

	var body: some View {
		let title = clip.title
		VStack {
			ZStack(alignment: .bottomTrailing) {
				if let thumbnail = thumbnail {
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

				HStack(spacing: 6) {
					Button(action: onFavorite) {
						Image(systemName: clip.isFavorite ? "heart.fill" : "heart")
							.foregroundStyle(clip.isFavorite ? .red : .white)
							.padding(6)
							.background(Color.black.opacity(0.5))
							.clipShape(Circle())
					}
					.buttonStyle(.plain)

					Button {
						showDeleteConfirmation = true
					} label: {
						Image(systemName: "trash")
							.foregroundStyle(.white)
							.padding(6)
							.background(Color.black.opacity(0.5))
							.clipShape(Circle())
					}
					.buttonStyle(.plain)
				}
				.padding(8)
			}
			.aspectRatio(16 / 9, contentMode: .fit)
			.cornerRadius(8)

			Text(title)
				.font(.caption)
				.lineLimit(1)
				.help(title)
		}
		.confirmationDialog(
			clip.kind == .draft ? "Delete this draft?" : "Delete this clip?",
			isPresented: $showDeleteConfirmation,
			titleVisibility: .visible
		) {
			Button("Delete", role: .destructive, action: onDelete)
			Button("Cancel", role: .cancel) {}
		} message: {
			Text(clip.kind == .draft
				? "This permanently deletes the draft from disk."
				: "This permanently deletes the clip file from disk.")
		}
		.task(id: clip.url) {
			let image = await ClipThumbnailCache.shared.thumbnail(for: clip)
			if !Task.isCancelled {
				thumbnail = image
			}
		}
	}
}

struct TrimEditorView: View {
	let clip: Clip
	@ObservedObject var appState: AppState
	@State private var draft: ClipDraft?
	@State private var compositionDuration = CMTime.zero

	@Default(.enabledUploadProviderIDs) private var enabledUploadProviderIDs
	@Default(.container) private var exportContainer
	@State private var playerView = AVPlayerView()
	@State private var isUploading = false
	@State private var uploadSuccess = false
	@State private var uploadFailed = false
	@State private var isTrimming = false
	@State private var showExportSheet = false
	@State private var revealAfterExport = false
	/// Key kept from when Litterbox was the only host with an expiry choice.
	@AppStorage("litterboxExpiration") private var uploadExpiration = "72h"
	@State private var uploadTask: Task<Void, Never>?
	@State private var uploadProgress: Double = 0.0
	@State private var uploadErrorMessage: String?
	@State private var showProgressPopover = false

	var body: some View {
		VStack {
			NativeVideoPlayerWrapper(playerView: playerView)
		}
		.toolbar {
			ToolbarItem {
				Button("Trim") {
					if playerView.canBeginTrimming {
						playerView.beginTrimming { result in
							if result == .okButton {
								Task { @MainActor in
									saveTrimmedClip()
								}
							}
						}
					}
				}
				.disabled(isTrimming)
			}
			if let draft, draft.audioRoles.contains(.desktop) {
				ToolbarItem {
					Button {
						toggleMute(.desktop)
					} label: {
						Image(systemName: draft.desktopMuted ? "speaker.slash" : "speaker.wave.2")
					}
					.help("Desktop Audio")
				}
			}
			if let draft, draft.audioRoles.contains(.microphone) {
				ToolbarItem {
					Button {
						toggleMute(.microphone)
					} label: {
						Image(systemName: draft.microphoneMuted ? "mic.slash" : "mic")
					}
					.help("Microphone")
				}
			}
			ToolbarItem {
				if clip.kind == .draft {
					Button("Export Draft", systemImage: "tray.and.arrow.up") {
						revealAfterExport = false
						showExportSheet = true
					}
					.labelStyle(.iconOnly)
					.help("Export Draft")
					.disabled(draft == nil || isTrimming)
				} else {
					Menu {
						Button("Copy to clipboard") {
							copyClipToPasteboard(clip.url)
						}

						ForEach(ClipUploadProvider.enabled(ids: enabledUploadProviderIDs)) { provider in
							if provider.supportsExpiration {
								Menu("Upload to \(provider.displayName)") {
									Picker("Expiration", selection: $uploadExpiration) {
										ForEach(provider.expirationOptions) { option in
											Text(option.label).tag(option.id)
										}
									}
									Button("Upload") {
										uploadClip(clip.url, provider: provider)
									}
								}
							} else {
								Button("Upload to \(provider.displayName)") {
									uploadClip(clip.url, provider: provider)
								}
							}
						}
					} label: {
						Label("Share", systemImage: "square.and.arrow.up")
					}
					.disabled(isUploading)
					.popover(isPresented: $showProgressPopover, arrowEdge: .bottom) {
						VStack(spacing: 16) {
							if uploadSuccess {
								Image(systemName: "checkmark.circle.fill")
									.resizable()
									.frame(width: 32, height: 32)
									.foregroundStyle(.green)
								Text("Upload Successful!")
									.font(.headline)
								Text("Link copied to clipboard.")
									.font(.subheadline)
									.foregroundStyle(.secondary)
							} else if uploadFailed {
								Image(systemName: "exclamationmark.triangle.fill")
									.resizable()
									.frame(width: 32, height: 32)
									.foregroundStyle(.orange)
								Text("Oops! Upload failed.")
									.font(.headline)
								Text(uploadErrorMessage ?? "The clip couldn't be uploaded.")
									.font(.subheadline)
									.foregroundStyle(.secondary)
									.multilineTextAlignment(.center)
							} else {
								Text("Uploading...")
									.font(.headline)
								ProgressView(value: uploadProgress)
									.progressViewStyle(.linear)
								HStack {
									Text("\(Int(uploadProgress * 100))%")
										.font(.caption)
										.foregroundStyle(.secondary)
									Spacer()
									Button("Cancel") {
										uploadTask?.cancel()
									}
								}
							}
						}
						.padding()
						.frame(width: 250)
					}
				}
			}
		}
		.sheet(isPresented: $showExportSheet) {
			DraftExportSheet(
				clip: clip, container: exportContainer, appState: appState, revealInFinder: revealAfterExport,
				playbackAsset: playerView.player?.currentItem?.asset)
		}
		.onChange(of: appState.draftToRevealInFinder, initial: true) {
			guard appState.draftToRevealInFinder == clip.id, clip.kind == .draft else { return }
			revealAfterExport = true
			showExportSheet = true
			appState.draftToRevealInFinder = nil
		}
		.task(id: clip.kind) {
			playerView.showsSharingServiceButton = clip.kind == .file
			playerView.showsFullScreenToggleButton = true
			guard clip.kind == .draft else {
				draft = nil
				playerView.player = AVPlayer(url: clip.url)
				return
			}
			do {
				let loaded = try ClipDraft.load(from: clip.url)
				let (item, duration) = try await DraftPlayback.makePlayerItem(
					draft: loaded, folder: clip.url)
				guard !Task.isCancelled else { return }
				draft = loaded
				compositionDuration = duration
				playerView.player = AVPlayer(playerItem: item)
			} catch {
				guard !Task.isCancelled else { return }
				AppLog.error(.library, "Failed to load draft:", error)
				playerView.player = AVPlayer()
			}
		}
	}

	private func saveTrimmedClip() {
		guard let currentItem = playerView.player?.currentItem else { return }

		if clip.kind == .draft {
			guard var updated = draft else { return }
			guard updated.applyTrim(
				start: currentItem.reversePlaybackEndTime,
				end: currentItem.forwardPlaybackEndTime,
				compositionDuration: compositionDuration)
			else { return }
			isTrimming = true
			draft = updated
			Task { @MainActor in
				do {
					_ = try await appState.clipLibrary.updateDraft(clip, draft: updated)
				} catch {
					AppLog.error(.library, "Failed to save draft trim:", error)
				}
				isTrimming = false
			}
			return
		}

		let asset = currentItem.asset

		var start = currentItem.reversePlaybackEndTime
		var end = currentItem.forwardPlaybackEndTime

		isTrimming = true
		Task {
			if !start.isValid { start = .zero }
			if !end.isValid {
				end = (try? await asset.load(.duration)) ?? .zero
			}

			let timeRange = CMTimeRange(start: start, end: end)

			guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
				isTrimming = false
				return
			}

			let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(clip.url.pathExtension)

			exportSession.outputURL = tempURL
			exportSession.outputFileType = clip.url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
			exportSession.timeRange = timeRange

			await exportSession.export()
			if exportSession.status == .completed {
				do {
					try ClipFileReplacer.replace(at: clip.url, with: tempURL)
					// The clip was rewritten in place, so its cached first frame
					// is no longer the frame it starts on.
					ClipThumbnailCache.shared.invalidate(clipID: clip.id)
				} catch {
					try? FileManager.default.removeItem(at: tempURL)
					print("Error saving trimmed clip: \(error)")
				}
			}
			isTrimming = false
		}
	}

	private func toggleMute(_ role: ExportAudioMix.Role) {
		guard var updated = draft else { return }
		switch role {
		case .desktop: updated.desktopMuted.toggle()
		case .microphone: updated.microphoneMuted.toggle()
		}
		draft = updated
		if let item = playerView.player?.currentItem {
			let tracks = (item.asset as? AVComposition)?.tracks(withMediaType: .audio) ?? []
			item.audioMix = DraftPlayback.audioMix(for: updated, tracks: tracks)
		}
		Task { @MainActor in
			do {
				_ = try await appState.clipLibrary.updateDraft(clip, draft: updated)
			} catch {
				AppLog.error(.library, "Failed to save draft mute:", error)
			}
		}
	}

	private func copyClipToPasteboard(_ url: URL) {
		NSPasteboard.general.clearContents()
		NSPasteboard.general.writeObjects([url as NSURL])
	}

	private func showUploadFailure(_ error: Error, provider: ClipUploadProvider) {
		isUploading = false
		uploadSuccess = false
		uploadErrorMessage = (error as? LocalizedError)?.errorDescription
		uploadFailed = true
		Task {
			try? await Task.sleep(nanoseconds: 5_000_000_000)
			uploadFailed = false
			uploadErrorMessage = nil
			showProgressPopover = false
		}
	}

	private func uploadClip(_ url: URL, provider: ClipUploadProvider) {
		isUploading = true
		uploadSuccess = false
		uploadFailed = false
		uploadErrorMessage = nil
		showProgressPopover = true
		uploadProgress = 0.0

		uploadTask = Task { @MainActor in
			do {
				let link = try await ClipUploader.shared.upload(
					clipAt: url,
					provider: provider,
					expirationID: provider.supportsExpiration ? uploadExpiration : nil
				) { fraction in
					Task { @MainActor in uploadProgress = fraction }
				}

				NSPasteboard.general.clearContents()
				NSPasteboard.general.setString(link.absoluteString, forType: .string)
				uploadSuccess = true
				try? await Task.sleep(nanoseconds: 2_500_000_000)
				uploadSuccess = false
				isUploading = false
				showProgressPopover = false
			} catch is CancellationError {
				isUploading = false
				showProgressPopover = false
			} catch {
				AppLog.error(.library, "Upload to \(provider.id) failed:", error)
				showUploadFailure(error, provider: provider)
			}
		}
	}
}

struct NativeVideoPlayerWrapper: NSViewRepresentable {
	let playerView: AVPlayerView

	func makeNSView(context _: Context) -> AVPlayerView {
		playerView
	}

	func updateNSView(_: AVPlayerView, context _: Context) {}
}
