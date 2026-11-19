// The mini player under every screen, and the full player: cover, scrubber, controls, AirPlay,
// volume, speed, sleep timer, equalizer and the queue.

import AVKit
import MediaPlayer
import SwiftUI

struct MiniPlayer: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var library: MusicLibrary
    @Binding var expanded: Bool

    var body: some View {
        if let track = player.current {
            VStack(spacing: 0) {
                ProgressView(value: player.duration > 0 ? player.position / player.duration : 0)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                HStack(spacing: 14) {
                    Artwork(key: track.artworkKey, size: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(track.trackArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { library.toggleFavorite(track.id) } label: {
                        Image(systemName: library.isFavorite(track.id) ? "heart.fill" : "heart").foregroundStyle(.pink)
                    }
                    Button { player.previous() } label: { Image(systemName: "backward.fill") }
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 32)
                    }
                    Button { player.next() } label: { Image(systemName: "forward.fill") }
                }
                .font(.title3)
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(.regularMaterial)
            .contentShape(Rectangle())
            .onTapGesture { expanded = true }
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var scrubbing: Double?
    @State private var showQueue = true
    @State private var showEQ = false
    @State private var queueSheet = false
    @State private var wide = true

    var body: some View {
        CompatStack {
            GeometryReader { geo in
                let wide = geo.size.width > 700 && geo.size.height > 600
                if wide {
                    HStack(alignment: .top, spacing: 30) {
                        controls(width: min(geo.size.width * 0.5, 520), cover: min(geo.size.width * 0.5, 520), compact: false)
                        if showQueue {
                            QueueView().frame(maxWidth: .infinity)
                        }
                    }
                    .padding(20)
                    .onAppear { self.wide = true }
                } else {
                    // iPhone: everything scrolls, the cover no taller than about 40 % of the screen.
                    ScrollView {
                        controls(width: geo.size.width - 40, cover: min(geo.size.width - 40, geo.size.height * 0.42), compact: true)
                            .frame(maxWidth: .infinity)
                            .padding(20)
                    }
                    .onAppear { self.wide = false }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { showEQ = true } label: { Label("Égaliseur", systemImage: "slider.vertical.3") }
                    Button { if wide { showQueue.toggle() } else { queueSheet = true } } label: { Label("File d'attente", systemImage: "list.bullet") }
                }
            }
            .sheet(isPresented: $showEQ) { EqualizerView() }
            .sheet(isPresented: $queueSheet) {
                CompatStack {
                    QueueView()
                        .padding(.horizontal)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { queueSheet = false } } }
                }
            }
        }
    }

    @ViewBuilder
    private func controls(width: CGFloat, cover: CGFloat, compact: Bool) -> some View {
        VStack(spacing: compact ? 14 : 22) {
            if let track = player.current {
                Artwork(key: track.artworkKey, size: cover, corner: 16)
                    .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
                    .scaleEffect(player.isPlaying ? 1 : 0.92)
                    .animation(.spring(response: 0.4, dampingFraction: 0.7), value: player.isPlaying)
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.title2.bold()).lineLimit(2)
                        Text(track.trackArtist).font(.title3).foregroundStyle(Color.accentColor).lineLimit(1)
                        Text([track.displayAlbum, track.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { library.toggleFavorite(track.id) } label: {
                        Image(systemName: library.isFavorite(track.id) ? "heart.fill" : "heart").font(.title2).foregroundStyle(.pink)
                    }
                    Menu { TrackMenu(track: track) } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                }
                VStack(spacing: 4) {
                    Slider(value: Binding(get: { scrubbing ?? player.position }, set: { scrubbing = $0 }),
                           in: 0...max(player.duration, 0.1)) { editing in
                        if !editing, let target = scrubbing {
                            player.seek(to: target)
                            scrubbing = nil
                        }
                    }
                    HStack {
                        Text(Format.duration(UInt32(scrubbing ?? player.position)))
                        Spacer()
                        if track.isLossless {
                            Text([track.fileExtension.uppercased(), track.bitDepth.map { "\($0) bits" }, track.sampleRate.map { String(format: "%.1f kHz", Double($0) / 1000) }]
                                .compactMap { $0 }.joined(separator: " · "))
                                .padding(.horizontal, 6)
                                .background(Color.purple.opacity(0.15), in: Capsule())
                        }
                        Spacer()
                        Text("-" + Format.duration(UInt32(max(0, player.duration - (scrubbing ?? player.position)))))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                HStack {
                    Button { player.toggleShuffle() } label: {
                        Image(systemName: "shuffle").foregroundStyle(player.shuffled ? Color.accentColor : .secondary)
                    }
                    Spacer()
                    Button { player.previous() } label: { Image(systemName: "backward.fill").font(compact ? .title : .largeTitle) }
                    Spacer()
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: compact ? 56 : 72))
                    }
                    Spacer()
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(compact ? .title : .largeTitle) }
                    Spacer()
                    Button { player.cycleRepeat() } label: {
                        Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                            .foregroundStyle(player.repeatMode == .off ? .secondary : Color.accentColor)
                    }
                }
                .font(.title2)
                .buttonStyle(.plain)
                HStack(spacing: 12) {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    VolumeSlider().frame(height: 30)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                    RoutePicker().frame(width: 34, height: 34)
                }
                HStack {
                    Menu {
                        ForEach([0.5, 0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 2.0], id: \.self) { s in
                            Button(String(format: "%g×", s)) { player.speed = Float(s) }
                        }
                    } label: {
                        Label(String(format: "%g×", player.speed), systemImage: "gauge.with.dots.needle.33percent")
                    }
                    Spacer()
                    Menu {
                        Button("Désactivé") { player.sleep(after: nil) }
                        Button("Fin du morceau") { player.sleepAtEndOfTrack() }
                        ForEach([5, 15, 30, 45, 60, 90], id: \.self) { m in
                            Button("\(m) minutes") { player.sleep(after: m) }
                        }
                    } label: {
                        if let end = player.sleepAt {
                            Label { Text(end, style: .timer) } icon: { Image(systemName: "moon.zzz.fill") }
                        } else {
                            Label(player.sleepAtTrackEnd ? "Fin du morceau" : "Minuterie", systemImage: "moon.zzz")
                        }
                    }
                    Spacer()
                    Button { showEQ = true } label: {
                        Label(player.eqEnabled ? "Égaliseur activé" : "Égaliseur", systemImage: "slider.vertical.3")
                    }
                }
                .font(.callout)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "music.note").font(.system(size: 60)).foregroundStyle(.secondary)
                    Text("Rien en lecture").foregroundStyle(.secondary)
                }
                .frame(width: width, height: width)
            }
        }
        .frame(width: width)
    }
}

struct QueueView: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var library: MusicLibrary

    var body: some View {
        let items = player.queue.items
        let index = player.queue.index ?? -1
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("À suivre").font(.title3.bold())
                Spacer()
                Button("Vider") { player.clearUpcoming() }.disabled(player.queue.upcoming.isEmpty)
                EditButton()
            }
            .padding(.bottom, 8)
            List {
                ForEach(Array(items.enumerated()), id: \.offset) { i, id in
                    if let track = library.track(id) {
                        TrackRow(track: track)
                            .opacity(i < index ? 0.45 : 1)
                            .listRowBackground(i == index ? Color.accentColor.opacity(0.12) : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { player.jump(toQueueIndex: i) }
                    }
                }
                .onMove { player.moveInQueue(from: $0, to: $1) }
                .onDelete { player.removeFromQueue(at: $0) }
            }
            .listStyle(.plain)
        }
    }
}

struct EqualizerView: View {
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatStack {
            VStack(spacing: 24) {
                Toggle("Égaliseur", isOn: $player.eqEnabled).font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(EQPreset.all) { preset in
                            Button(preset.name) { player.applyPreset(preset) }
                                .buttonStyle(.bordered)
                                .tint(player.eqGains == preset.gains && player.eqEnabled ? .accentColor : .secondary)
                        }
                    }
                }
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(0..<10, id: \.self) { i in
                        VStack(spacing: 8) {
                            Text(String(format: "%+.0f", player.eqGains[i])).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            VerticalSlider(value: Binding(get: { player.eqGains[i] }, set: { player.eqGains[i] = $0; player.eqEnabled = true }), range: -12...12)
                                .frame(height: 220)
                            Text(EQPreset.label(EQPreset.frequencies[i])).font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .opacity(player.eqEnabled ? 1 : 0.4)
                VStack(alignment: .leading) {
                    Text("Préampli : \(String(format: "%+.0f dB", player.preamp))").font(.subheadline)
                    Slider(value: $player.preamp, in: -12...12, step: 1)
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Égaliseur")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) { Button("Remettre à plat") { player.eqGains = Array(repeating: 0, count: 10); player.preamp = 0 } }
            }
        }
    }
}

struct VerticalSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let fraction = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            ZStack(alignment: .bottom) {
                Capsule().fill(Color(.tertiarySystemFill)).frame(width: 6)
                Capsule().fill(Color.accentColor).frame(width: 6, height: max(6, h * fraction))
                Circle().fill(.white).shadow(radius: 2).frame(width: 24, height: 24)
                    .offset(y: -(h - 24) * fraction)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = Float(1 - min(max(g.location.y / h, 0), 1))
                value = (range.lowerBound + f * (range.upperBound - range.lowerBound)).rounded()
            })
        }
    }
}

/// The system volume slider.
struct VolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.showsVolumeSlider = true
        return v
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

/// AirPlay and Bluetooth outputs.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        return v
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
