import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var engine: BroadcastEngine
    @Environment(\.dismiss) private var dismiss
    @State private var showLog = false

    private var s: Binding<StreamSettings> { $engine.settings }

    var body: some View {
        NavigationStack {
            Form {
                if engine.isLive {
                    Section { Text("Los cambios se aplican la próxima vez que empieces a transmitir.").font(.footnote) }
                }
                Section("Fuente de vídeo") {
                    Picker("Fuente", selection: s.source) {
                        ForEach(CameraCapture.availableSources()) { Text($0.label).tag($0) }
                    }
                    Picker("Orientación", selection: s.orientation) {
                        ForEach(CaptureOrientation.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Estabilización (añade latencia)", isOn: s.stabilization)
                }
                Section("Vídeo H.264") {
                    Picker("Resolución", selection: s.resolution) {
                        ForEach(VideoResolution.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Fotogramas por segundo", selection: s.fps) {
                        ForEach(StreamSettings.fpsOptions, id: \.self) { Text("\($0)").tag($0) }
                    }
                    Stepper("Tasa de bits: \(engine.settings.videoBitrateKbps / 1000) Mb/s",
                            value: s.videoBitrateKbps, in: 1000...50000, step: 1000)
                    Picker("Fotograma clave cada", selection: s.keyFrameIntervalSec) {
                        Text("0,5 s").tag(0.5); Text("1 s").tag(1.0); Text("2 s").tag(2.0)
                    }
                    Picker("Perfil", selection: s.profile) {
                        ForEach(H264Profile.allCases) { Text($0.label).tag($0) }
                    }
                }
                Section("Audio AAC") {
                    Toggle("Enviar audio del micrófono", isOn: s.audioEnabled)
                    Picker("Tasa de bits", selection: s.audioBitrateKbps) {
                        ForEach([64, 96, 128, 192, 256], id: \.self) { Text("\($0) kb/s").tag($0) }
                    }
                    Picker("Frecuencia", selection: s.audioSampleRate) {
                        Text("48 kHz").tag(48000); Text("44,1 kHz").tag(44100)
                    }
                    Toggle("Estéreo (si el micrófono lo admite)", isOn: s.audioStereo)
                }
                Section {
                    Toggle("Activar SRT", isOn: s.srtEnabled)
                    Picker("Modo", selection: s.srtMode) {
                        ForEach(SrtMode.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    if engine.settings.srtMode != "listener" {
                        TextField("IP del equipo con vMix", text: s.srtHost)
                            .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    numberField("Puerto", s.srtPort)
                    numberField("Latencia (ms)", s.srtLatencyMs)
                    SecureField("Contraseña (opcional, 10–79 caracteres)", text: s.srtPassphrase)
                    Picker("Cifrado", selection: s.srtKeyLength) {
                        Text("AES-128").tag(16); Text("AES-192").tag(24); Text("AES-256").tag(32)
                    }
                    TextField("Stream ID (opcional)", text: s.srtStreamId)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("SRT (MPEG-TS)") } footer: {
                    Text("Caller: el iPhone llama a vMix (entrada SRT en modo Listener). Listener: vMix llama al iPhone, a srt://\(NetworkInfo.primaryIP):\(engine.settings.srtPort).")
                }
                Section {
                    Toggle("Activar servidor RTSP", isOn: s.rtspEnabled)
                    numberField("Puerto", s.rtspPort)
                    TextField("Ruta", text: s.rtspPath).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("RTSP") } footer: {
                    Text("En vMix: rtsp://\(NetworkInfo.primaryIP):\(engine.settings.rtspPort)/\(engine.settings.rtspPath)")
                }
                Section {
                    Toggle("Activar RTP", isOn: s.rtpEnabled)
                    TextField("IP de destino", text: s.rtpHost)
                        .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                    numberField("Puerto de vídeo (par)", s.rtpPort)
                } header: { Text("RTP + SDP") } footer: {
                    Text("Vídeo en el puerto indicado y audio en el puerto + 2. Mientras transmites, comparte el archivo SDP desde la pantalla principal.")
                }
                Section("Redes del iPhone") {
                    ForEach(engine.links) { l in
                        HStack { Text(l.kind.rawValue); Spacer(); Text("\(l.ipv4)/\(l.prefixLength)").font(.footnote.monospaced()) }
                    }
                    if engine.links.isEmpty { Text("Sin red activa").foregroundStyle(.secondary) }
                }
                Section("Diagnóstico") {
                    Button("Ver registro") { showLog = true }
                    let errs = engine.settings.validate()
                    ForEach(errs, id: \.self) { Text($0).foregroundStyle(.red).font(.footnote) }
                }
                Section {
                    Button("Restablecer valores por defecto", role: .destructive) { engine.settings = StreamSettings() }
                }
            }
            .navigationTitle("Ajustes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } } }
            .sheet(isPresented: $showLog) { LogView() }
        }
    }

    private func numberField(_ title: String, _ value: Binding<Int>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 120)
        }
    }
}

struct LogView: View {
    @State private var text = AppLog.shared.text
    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? "Sin entradas" : text)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Registro")
            .toolbar {
                ToolbarItem { Button("Actualizar") { text = AppLog.shared.text } }
                ToolbarItem(placement: .topBarLeading) { ShareLink(item: text) { Image(systemName: "square.and.arrow.up") } }
            }
        }
    }
}
