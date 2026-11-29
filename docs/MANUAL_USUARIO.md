# Manual de uso

## Pantalla principal

- **Vista previa** de la cámara (pellizca para hacer zoom).
- Arriba: estado (**LISTO**, **CONECTANDO**, **EN DIRECTO**), tiempo, fotogramas por segundo reales, aviso de temperatura e IP del iPhone.
- Avisos en amarillo (red) y rojo (errores).
- Panel de salidas: estado de cada protocolo, dirección a usar en vMix, tasa de bits real, fotogramas enviados y descartados, clientes RTSP, y en SRT el RTT, paquetes perdidos y retransmitidos.
- Abajo: ⚙︎ Ajustes, 📊 mostrar u ocultar estadísticas, linterna, bloqueo de enfoque y exposición, y **TRANSMITIR / DETENER**.

## Ajustes

| Sección | Opciones |
|---|---|
| Fuente | Cámara trasera (gran angular, ultra gran angular, teleobjetivo, según el modelo), frontal, cámara USB (solo iPad), señal de prueba; orientación horizontal o vertical; estabilización |
| Vídeo | 720p, 1080p o 4K; 24, 25, 30, 50 o 60 fps; tasa de bits de 1 a 50 Mb/s; fotograma clave cada 0,5, 1 o 2 s; perfil Baseline, Main o High |
| Audio | Activar micrófono; 64 a 256 kb/s; 48 o 44,1 kHz; estéreo si el micrófono lo admite |
| SRT | Modo, IP de vMix, puerto, latencia, contraseña y cifrado AES-128/192/256, Stream ID |
| RTSP | Puerto y ruta |
| RTP | IP de destino y puerto de vídeo (el audio va al puerto + 2) |
| Redes | Interfaces activas del iPhone con su IP |
| Diagnóstico | Registro de la app (se puede compartir) |

Si una cámara no admite la combinación de resolución y fps elegida, la app lo dice en lugar de transmitir con otra calidad.

## Señal de prueba

Barras de color, un cuadro en movimiento, contador de fotogramas y un tono de 1 kHz. Pasa por el mismo
codificador y las mismas salidas que la cámara: sirve para comprobar la conexión con vMix sin cámara.

## Valores recomendados para vMix en red local

1080p, 30 fps, 8 Mb/s, fotograma clave cada 1 s, perfil High, SRT Caller con 120 ms de latencia
(200–500 ms si la Wi-Fi es inestable).
