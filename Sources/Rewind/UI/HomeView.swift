import AVKit
import Defaults
import SwiftUI

struct HomeView: View {
	@ObservedObject var appState: AppState
	@State private var selectedClip: Clip?
	@State private var selectedCategory: String? = "all"

	let columns = [GridItem(.adaptive(minimum: 160, maximum: 240), spacing: 16)]

	var filteredClips: [Clip] {
		switch selectedCategory {
		case "favorites":
			return appState.clipLibrary.clips.filter { $0.isFavorite }
		default:
			return appState.clipLibrary.clips
		}
	}

	var body: some View {
		NavigationSplitView {
			List(selection: $selectedCategory) {
				NavigationLink(value: "all") {
					Label("All Clips", systemImage: "square.grid.2x2")
				}
				NavigationLink(value: "favorites") {
					Label("Favorites", systemImage: "heart")
				}
			}
			.navigationTitle("Library")
			.frame(minWidth: 150)
		} content: {
			ScrollView {
				if filteredClips.isEmpty {
					Text(selectedCategory == "favorites" ? "No favorites yet." : "No clips yet.")
						.foregroundStyle(.secondary)
						.padding()
				} else {
					LazyVGrid(columns: columns, spacing: 16) {
						ForEach(filteredClips) { clip in
							Button {
								selectedClip = clip
							} label: {
								ClipCard(clip: clip, onFavorite: {
									appState.clipLibrary.toggleFavorite(clip: clip)
								}, onDelete: {
									if selectedClip?.id == clip.id {
										selectedClip = nil
									}
									Task { await appState.clipLibrary.deleteClip(clip) }
									appState.clipWasDeleted(clip)
								})
								.overlay(
									RoundedRectangle(cornerRadius: 8)
										.stroke(selectedClip?.id == clip.id ? Color.accentColor : Color.clear, lineWidth: 3)
								)
							}
							.buttonStyle(.plain)
						}
					}
					.padding()
				}
			}
			.navigationTitle(selectedCategory == "favorites" ? "Favorites" : "All Clips")
			.frame(minWidth: 300)
		} detail: {
			if let clip = selectedClip {
				TrimEditorView(clip: clip, appState: appState)
					.id(clip.id)
			} else {
				Text("Select a clip to view and edit.")
					.foregroundStyle(.secondary)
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
		selectedCategory = "all"
		selectedClip = clip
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

			Text(clip.createdAt, style: .date)
				.font(.caption)
		}
		.confirmationDialog("Delete this clip?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
			Button("Delete", role: .destructive, action: onDelete)
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("This permanently deletes the clip file from disk.")
		}
		.task(id: clip.id) {
			if thumbnail == nil {
				thumbnail = await ClipThumbnailCache.shared.thumbnail(for: clip)
			}
		}
	}
}

struct TrimEditorView: View {
	@State private var clip: Clip
	@ObservedObject var appState: AppState
	@State private var project: ClipProject?
	@State private var compositionDuration = CMTime.zero

	init(clip: Clip, appState: AppState) {
		_clip = State(initialValue: clip)
		_appState = ObservedObject(wrappedValue: appState)
	}
	@Default(.enabledUploadProviderIDs) private var enabledUploadProviderIDs
	@State private var playerView = AVPlayerView()
	@State private var isUploading = false
	@State private var uploadSuccess = false
	@State private var uploadFailed = false
	@State private var isTrimming = false
	@State private var isExporting = false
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
				.disabled(isTrimming || isExporting)
			}
			if let project, project.audioRoles.contains(.desktop) {
				ToolbarItem {
					Button {
						toggleMute(.desktop)
					} label: {
						Image(systemName: project.desktopMuted ? "speaker.slash" : "speaker.wave.2")
					}
					.help("Desktop Audio")
					.disabled(isExporting)
				}
			}
			if let project, project.audioRoles.contains(.microphone) {
				ToolbarItem {
					Button {
						toggleMute(.microphone)
					} label: {
						Image(systemName: project.microphoneMuted ? "mic.slash" : "mic")
					}
					.help("Microphone")
					.disabled(isExporting)
				}
			}
			if project != nil {
				ToolbarItem {
					Button {
						Task { @MainActor in
							_ = await materializedURL()
						}
					} label: {
						Image(systemName: "square.and.arrow.down")
					}
					.help("Export")
					.disabled(isExporting)
				}
			}
			ToolbarItem {
				HStack {
					Menu {
						Button("Copy to clipboard") {
							Task { @MainActor in
								if let url = await materializedURL() {
									copyClipToPasteboard(url)
								}
							}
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
										Task { @MainActor in
											if let url = await materializedURL() {
												uploadClip(url, provider: provider)
											}
										}
									}
								}
							} else {
								Button("Upload to \(provider.displayName)") {
									Task { @MainActor in
										if let url = await materializedURL() {
											uploadClip(url, provider: provider)
										}
									}
								}
							}
						}
					} label: {
						Label("Share", systemImage: "square.and.arrow.up")
					}
					.disabled(isUploading || isExporting)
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
		.onAppear {
			playerView.showsSharingServiceButton = clip.kind == .file
			playerView.showsFullScreenToggleButton = true
			if clip.kind == .project {
				Task { @MainActor in
					do {
						let loaded = try ClipProject.load(from: clip.url)
						let (item, duration) = try await ProjectPlayback.makePlayerItem(
							project: loaded, folder: clip.url)
						project = loaded
						compositionDuration = duration
						playerView.player = AVPlayer(playerItem: item)
					} catch {
						AppLog.error(.library, "Failed to load project:", error)
						playerView.player = AVPlayer()
					}
				}
			} else {
				playerView.player = AVPlayer(url: clip.url)
			}
		}
	}

	private func saveTrimmedClip() {
		guard let currentItem = playerView.player?.currentItem else { return }

		if clip.kind == .project {
			guard var updated = project else { return }
			guard updated.applyTrim(
				start: currentItem.reversePlaybackEndTime,
				end: currentItem.forwardPlaybackEndTime,
				compositionDuration: compositionDuration)
			else { return }
			isTrimming = true
			project = updated
			Task { @MainActor in
				do {
					clip = try await appState.clipLibrary.updateProject(clip, project: updated)
				} catch {
					AppLog.error(.library, "Failed to save project trim:", error)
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

	private func materializedURL() async -> URL? {
		guard clip.kind == .project else { return clip.url }
		guard !isExporting else { return nil }
		isExporting = true
		defer { isExporting = false }
		do {
			let url = try await appState.fileURL(for: clip)
			if let converted = appState.clipLibrary.clips.first(where: { $0.id == clip.id }) {
				clip = converted
			}
			// the folder the composition read from is gone now
			project = nil
			playerView.player = AVPlayer(url: url)
			playerView.showsSharingServiceButton = true
			return url
		} catch {
			AppLog.error(.library, "Failed to render project:", error)
			return nil
		}
	}

	private func toggleMute(_ role: ExportAudioMix.Role) {
		guard var updated = project else { return }
		switch role {
		case .desktop: updated.desktopMuted.toggle()
		case .microphone: updated.microphoneMuted.toggle()
		}
		project = updated
		if let item = playerView.player?.currentItem {
			let tracks = (item.asset as? AVComposition)?.tracks(withMediaType: .audio) ?? []
			item.audioMix = ProjectPlayback.audioMix(for: updated, tracks: tracks)
		}
		Task { @MainActor in
			do {
				_ = try await appState.clipLibrary.updateProject(clip, project: updated)
			} catch {
				AppLog.error(.library, "Failed to save project mute:", error)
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
