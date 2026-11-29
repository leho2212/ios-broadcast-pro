# Solución de problemas

| Síntoma | Causa probable | Qué hacer |
|---|---|---|
| SRT se queda en «conectando» / «reconectando» | vMix no está en Listener, puerto o IP incorrectos, cortafuegos de Windows | Revisa el modo y el puerto en ambos lados; permite UDP en el cortafuegos |
| SRT conecta y se corta enseguida | Contraseña o cifrado distintos | Usa la misma contraseña y el mismo AES en los dos lados, o ninguna |
| vMix no encuentra el RTSP | Permiso de red local denegado, IP equivocada | *Ajustes › Broadcast Pro › Red local*; usa la IP que muestra la app |
| Imagen con cortes por Wi-Fi | Red saturada o 2,4 GHz | Sube la latencia SRT a 300–500 ms, baja la tasa de bits, usa 5 GHz o Ethernet |
| «Esta cámara no admite …» | La combinación de resolución y fps no existe en esa cámara | Elige otra resolución o fps (p. ej. 4K a 60 solo en algunos modelos y cámaras) |
| La transmisión se para al bloquear el iPhone | Limitación de iOS | Mantén la app en primer plano |
| Aviso de temperatura | Uso prolongado en 4K/60 o al sol | Baja a 1080p/30, quita la funda, ventila el teléfono |
| RTP sin imagen en vMix | SDP antiguo | Comparte de nuevo el SDP tras cambiar resolución o perfil |

El registro detallado está en *Ajustes › Diagnóstico › Ver registro* y se puede compartir.
