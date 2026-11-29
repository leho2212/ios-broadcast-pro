import SwiftUI

struct ContentView: View {
    @EnvironmentObject var engine: BroadcastEngine
    @State private var showSettings = false
    @State private var showStats = true
    @State private var zoom: CGFloat = 1
    @State private var zoomStart: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            preview
            VStack(spacing: 8) {
                topBar
                if let i = engine.interruption { banner(i, color: .orange) }
                ForEach(engine.warnings, id: \.self) { banner($0, color: .yellow) }
                if let e = engine.errorMessage { banner(e, color: .red) }
                Spacer()
                if showStats && !engine.outputs.isEmpty { outputsPanel }
                bottomBar
            }
            .padding(12)
        }
        .sheet(isPresented: $showSettings, onDismiss: { engine.preparePreview() }) {
            SettingsView().environmentObject(engine)
        }
    }

    // MARK: - Vista previa

    @ViewBuilder private var preview: some View {
        if engine.settings.source == .testPattern {
            VStack(spacing: 8) {
                Image(systemName: "square.grid.3x3.fill").font(.system(size: 48))
                Text("Señal de prueba: barras de color, contador y tono de 1 kHz").multilineTextAlignment(.center)
                if engine.isLive { Text("Transmitiendo la señal de prueba").font(.footnote).foregroundStyle(.secondary) }
            }
            .foregroundStyle(.white.opacity(0.8))
            .padding()
        } else if engine.previewRunning {
            CameraPreview(session: engine.camera.session, landscape: engine.settings.orientation == .landscape)
                .ignoresSafeArea()
                .gesture(MagnificationGesture()
                    .onChanged { v in
                        zoom = max(1, zoomStart * v)
                        engine.camera.setZoom(zoom)
                    }
                    .onEnded { _ in zoomStart = zoom })
        } else {
            Text("Preparando cámara…").foregroundStyle(.secondary)
        }
    }

    // MARK: - Barra superior

    private var topBar: some View {
        HStack(spacing: 8) {
            statusPill
            if engine.isLive {
                Text(timeString(engine.elapsed)).monospacedDigit()
                Text("\(Int(engine.fps)) fps").monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer()
            thermalBadge
            Text(NetworkInfo.primaryIP).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        .font(.subheadline.weight(.semibold))
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var statusPill: some View {
        let live = engine.outputs.contains { $0.state == .live }
        let connecting = engine.outputs.contains { $0.state == .connecting || $0.state == .reconnecting }
        let text = !engine.isLive ? "LISTO" : (live ? "EN DIRECTO" : (connecting ? "CONECTANDO" : "ESPERANDO"))
        let color: Color = !engine.isLive ? .gray : (live ? .red : .orange)
        return Text(text)
            .font(.caption.weight(.heavy))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(color, in: Capsule())
            .foregroundStyle(.white)
    }

    @ViewBuilder private var thermalBadge: some View {
        switch engine.thermal {
        case .serious: Label("Caliente", systemImage: "thermometer.high").foregroundStyle(.orange).font(.caption)
        case .critical: Label("Temperatura crítica", systemImage: "thermometer.high").foregroundStyle(.red).font(.caption)
        default: EmptyView()
        }
    }

    private func banner(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(color.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.7)))
    }

    // MARK: - Salidas y estadísticas

    private var outputsPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !engine.videoInfo.isEmpty { Text(engine.videoInfo).font(.caption).foregroundStyle(.secondary) }
            ForEach(engine.outputs) { o in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Circle().fill(color(o.state)).frame(width: 9, height: 9)
                        Text(o.name).bold()
                        Text(label(o.state)).foregroundStyle(color(o.state))
                        Spacer()
                        if let s = o.snapshot { Text(String(format: "%.1f Mb/s", Double(s.bitrateBps) / 1e6)).monospacedDigit() }
                    }
                    Text(o.endpoint).font(.caption.monospaced()).textSelection(.enabled)
                    if let s = o.snapshot { Text(statsLine(s)).font(.caption2.monospaced()).foregroundStyle(.secondary) }
                    if let m = o.message, o.state != .live { Text(m).font(.caption2).foregroundStyle(.secondary) }
                }
            }
            if engine.settings.rtpEnabled, engine.isLive, let sdp = engine.rtpSdp() {
                ShareLink(item: sdp, preview: SharePreview("BroadcastPro.sdp")) {
                    Label("Compartir archivo SDP para RTP", systemImage: "square.and.arrow.up")
                }
                .font(.caption)
            }
        }
        .font(.footnote)
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func statsLine(_ s: TransportStats.Snapshot) -> String {
        var parts = ["enviados \(s.framesSent)", "descartados \(s.framesDropped)"]
        if s.clients >= 0 { parts.append("clientes \(s.clients)") }
        if s.rttMs >= 0 { parts.append(String(format: "RTT %.0f ms", s.rttMs)) }
        if s.packetsLost >= 0 { parts.append("perdidos \(s.packetsLost)") }
        if s.packetsRetransmitted >= 0 { parts.append("retrans. \(s.packetsRetransmitted)") }
        if s.reconnects > 0 { parts.append("reconexiones \(s.reconnects)") }
        return parts.joined(separator: " · ")
    }

    private func label(_ s: SinkState) -> String {
        switch s {
        case .idle: return "inactiva"
        case .connecting: return "conectando"
        case .waitingForReceiver: return "esperando receptor"
        case .live: return "en directo"
        case .reconnecting: return "reconectando"
        case .error: return "error"
        case .stopped: return "detenida"
        }
    }

    private func color(_ s: SinkState) -> Color {
        switch s {
        case .live: return .green
        case .connecting, .waitingForReceiver, .reconnecting: return .orange
        case .error: return .red
        default: return .gray
        }
    }

    // MARK: - Barra inferior

    private var bottomBar: some View {
        HStack(spacing: 14) {
            Button { showSettings = true } label: { Image(systemName: "gearshape.fill") }
                .accessibilityLabel("Ajustes")
            Button { showStats.toggle() } label: { Image(systemName: showStats ? "chart.bar.fill" : "chart.bar") }
                .accessibilityLabel("Estadísticas")
            if engine.settings.source != .testPattern {
                Button { engine.torch.toggle() } label: { Image(systemName: engine.torch ? "flashlight.on.fill" : "flashlight.off.fill") }
                    .accessibilityLabel("Linterna")
                Button { engine.focusLocked.toggle() } label: { Image(systemName: engine.focusLocked ? "lock.fill" : "lock.open") }
                    .accessibilityLabel("Bloquear enfoque y exposición")
            }
            Spacer()
            Button {
                engine.isLive ? engine.stop() : engine.start()
            } label: {
                Text(engine.isLive ? "DETENER" : "TRANSMITIR")
                    .font(.headline)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .background(engine.isLive ? Color.gray : Color.red, in: Capsule())
                    .foregroundStyle(.white)
            }
            .accessibilityIdentifier("startStop")
        }
        .font(.title3)
        .foregroundStyle(.white)
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func timeString(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }
}
