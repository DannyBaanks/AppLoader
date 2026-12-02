import SwiftUI
import iLoaderIOSCore

public struct MiniPlayerBar: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var audio: AudioEngine
    let onTapExpand: () -> Void

    public var body: some View {
        if let track = audio.currentTrack {
            HStack(spacing: 12) {
                ArtworkImageView(
                    url: library.artworkURL(for: track),
                    audioURL: library.fileURL(for: track),
                    title: track.title,
                    cornerRadius: 8,
                    size: 44
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ISyTheme.textPrimary)
                        .lineLimit(1)
                    Text(track.displayArtist)
                        .font(.caption)
                        .foregroundStyle(ISyTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(action: { audio.togglePlayPause() }) {
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .foregroundStyle(ISyTheme.neonGreen)
                        .frame(width: 40, height: 40)
                }
                Button(action: { audio.nextTrack() }) {
                    Image(systemName: "forward.fill")
                        .font(.subheadline)
                        .foregroundStyle(ISyTheme.textPrimary)
                        .frame(width: 36, height: 36)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(ISyTheme.surfaceElevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(ISyTheme.electricPurple.opacity(0.4), lineWidth: 1)
                    )
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapExpand)
        }
    }
}

public struct NowPlayingView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @State private var showQueue = false
    @State private var isDraggingSlider = false
    @State private var dragTime: Double = 0

    public var body: some View {
        NavigationStack {
            ZStack {
                ISyTheme.background.ignoresSafeArea()
                RadialGradient(
                    colors: [ISyTheme.electricPurple.opacity(0.22), Color.clear],
                    center: .top,
                    startRadius: 20,
                    endRadius: 380
                ).ignoresSafeArea()

                if let track = audio.currentTrack {
                    VStack(spacing: 24) {
                        HStack {
                            Button(action: { dismiss() }) {
                                Image(systemName: "chevron.down")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(ISyTheme.textSecondary)
                            }
                            Spacer()
                            VStack(spacing: 2) {
                                Text("REPRODUCIENDO AHORA")
                                    .font(.caption2.weight(.bold))
                                    .tracking(1.4)
                                    .foregroundStyle(ISyTheme.neonGreen)
                                Text(audio.activeRouteName)
                                    .font(.caption2)
                                    .foregroundStyle(ISyTheme.textSecondary)
                            }
                            Spacer()
                            if library.state.showMalbolgato {
                                MalbolgatoBadge(size: 30)
                            } else {
                                Color.clear.frame(width: 30, height: 30)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 12)

                        ArtworkImageView(
                            url: library.artworkURL(for: track),
                            audioURL: library.fileURL(for: track),
                            title: track.title,
                            cornerRadius: 22,
                            size: 290
                        )
                        .shadow(color: ISyTheme.electricPurple.opacity(0.35), radius: 24, y: 12)

                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.title)
                                    .font(.title2.weight(.bold))
                                    .foregroundStyle(ISyTheme.textPrimary)
                                    .lineLimit(2)
                                Text("\(track.displayArtist) • \(track.displayAlbum)")
                                    .font(.subheadline)
                                    .foregroundStyle(ISyTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(action: { library.toggleFavorite(track.id) }) {
                                Image(systemName: library.isFavorite(track.id) ? "heart.fill" : "heart")
                                    .font(.title2)
                                    .foregroundStyle(library.isFavorite(track.id) ? ISyTheme.neonGreen : ISyTheme.textSecondary)
                                    .frame(width: 44, height: 44)
                            }
                        }
                        .padding(.horizontal, 24)

                        VStack(spacing: 6) {
                            Slider(
                                value: Binding(
                                    get: { isDraggingSlider ? dragTime : audio.currentTime },
                                    set: { newVal in
                                        dragTime = newVal
                                        isDraggingSlider = true
                                    }
                                ),
                                in: 0...max(1, audio.duration),
                                onEditingChanged: { editing in
                                    if !editing {
                                        audio.seek(to: dragTime)
                                        isDraggingSlider = false
                                    }
                                }
                            )
                            .tint(ISyTheme.neonGreen)

                            HStack {
                                Text(formatSeconds(isDraggingSlider ? dragTime : audio.currentTime))
                                Spacer()
                                Text(track.format.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(ISyTheme.surfaceElevated)
                                    .clipShape(Capsule())
                                    .foregroundStyle(ISyTheme.electricPurple)
                                Spacer()
                                Text(formatSeconds(audio.duration))
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ISyTheme.textSecondary)
                        }
                        .padding(.horizontal, 24)

                        HStack(spacing: 28) {
                            Button(action: { audio.toggleShuffle() }) {
                                Image(systemName: "shuffle")
                                    .font(.title3)
                                    .foregroundStyle(library.state.shuffleEnabled ? ISyTheme.neonGreen : ISyTheme.textSecondary)
                            }
                            Button(action: { audio.previousTrack() }) {
                                Image(systemName: "backward.fill")
                                    .font(.title)
                                    .foregroundStyle(ISyTheme.textPrimary)
                            }
                            Button(action: { audio.togglePlayPause() }) {
                                ZStack {
                                    Circle()
                                        .fill(ISyTheme.accentGradient)
                                        .frame(width: 72, height: 72)
                                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.title.weight(.bold))
                                        .foregroundStyle(Color.black)
                                }
                            }
                            Button(action: { audio.nextTrack() }) {
                                Image(systemName: "forward.fill")
                                    .font(.title)
                                    .foregroundStyle(ISyTheme.textPrimary)
                            }
                            Button(action: { audio.cycleRepeatMode() }) {
                                Image(systemName: library.state.repeatMode.symbolName)
                                    .font(.title3)
                                    .foregroundStyle(library.state.repeatMode != .off ? ISyTheme.neonGreen : ISyTheme.textSecondary)
                            }
                        }

                        HStack {
                            Button(action: { showQueue = true }) {
                                Label("Cola (\(audio.queue.count))", systemImage: "list.bullet")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ISyTheme.textPrimary)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .background(ISyTheme.surfaceElevated)
                                    .clipShape(Capsule())
                            }
                            Spacer()
                            Label(
                                library.state.crossfadeEnabled ? "Crossfade \(Int(library.state.crossfadeSeconds))s" : "Gapless",
                                systemImage: "waveform.path"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ISyTheme.neonGreen)
                        }
                        .padding(.horizontal, 24)

                        Spacer()
                    }
                } else {
                    VStack(spacing: 12) {
                        if library.state.showMalbolgato {
                            MalbolgatoBadge(size: 56)
                        }
                        Text("Nada reproduciéndose")
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                }
            }
            .sheet(isPresented: $showQueue) {
                QueueEditorView(library: library, audio: audio)
            }
        }
    }

    private func formatSeconds(_ secs: Double) -> String {
        let clamped = max(0, Int(secs))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }
}

public struct QueueEditorView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            List {
                ForEach(Array(audio.queue.enumerated()), id: \.offset) { idx, track in
                    HStack(spacing: 12) {
                        if idx == audio.currentIndex {
                            Image(systemName: "waveform")
                                .foregroundStyle(ISyTheme.neonGreen)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.body.weight(idx == audio.currentIndex ? .bold : .regular))
                                .foregroundStyle(idx == audio.currentIndex ? ISyTheme.neonGreen : ISyTheme.textPrimary)
                            Text(track.displayArtist)
                                .font(.caption)
                                .foregroundStyle(ISyTheme.textSecondary)
                        }
                        Spacer()
                        Text(track.formattedDuration)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                    .listRowBackground(ISyTheme.surface)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        audio.play(tracks: audio.queue, startAt: idx)
                    }
                }
                .onMove { src, dst in audio.moveQueueItem(from: src, to: dst) }
                .onDelete { offsets in audio.removeQueueItem(at: offsets) }
            }
            .scrollContentBackground(.hidden)
            .background(ISyTheme.background)
            .navigationTitle("Cola de reproducción")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
