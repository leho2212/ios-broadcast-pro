# Configurar vMix

> Estas instrucciones siguen la interfaz de entradas de vMix. Aún no se han comprobado con un iPhone real
> (ver [PLAN_DE_PRUEBAS.md](PLAN_DE_PRUEBAS.md)); la recepción sí se ha comprobado con FFmpeg, que es lo
> que vMix usa internamente para estos protocolos.

## SRT, iPhone en Caller (recomendado)

1. vMix: *Add Input › Stream / SRT* › Stream Type **SRT (Listener)**, puerto (p. ej. 9000), latencia 120 ms o más,
   y la contraseña si la usas (la misma en ambos lados, con el mismo cifrado AES).
2. iPhone: Ajustes › SRT › modo **Caller**, IP del PC con vMix, el mismo puerto.
3. Pulsa **TRANSMITIR**. La salida SRT pasa a *en directo* cuando vMix acepta la llamada.

El PC con vMix debe permitir el puerto UDP en su cortafuegos.

## SRT, iPhone en Listener

1. iPhone: modo **Listener**, puerto (p. ej. 9000). Pulsa **TRANSMITIR**; la app muestra `srt://IP:9000`.
2. vMix: *Add Input › Stream / SRT* › **SRT (Caller)**, la IP del iPhone y el puerto.

## RTSP

1. iPhone: activa RTSP (puerto 8554, ruta `live`) y pulsa **TRANSMITIR**.
2. vMix: *Add Input › Stream / SRT* › Stream Type **RTSP**, URL `rtsp://IP-del-iPhone:8554/live`.
   Si se corta con Wi-Fi, prueba **RTSP over TCP**.

Hasta 4 clientes a la vez.

## RTP + SDP

1. iPhone: activa RTP con la IP del PC y un puerto par (p. ej. 5004; el audio va al 5006). Pulsa **TRANSMITIR**.
2. En el panel de salidas pulsa **Compartir archivo SDP para RTP** y envíalo al PC (AirDrop, correo…).
3. vMix: *Add Input › Stream / SRT*, y abre el archivo `.sdp` como URL (`C:\ruta\BroadcastPro.sdp`).

El SDP depende de la resolución y del perfil: si cambias esos ajustes, vuelve a enviar el archivo.
