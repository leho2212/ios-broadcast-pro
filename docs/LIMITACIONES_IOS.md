# Limitaciones de iOS

- **Segundo plano**: iOS detiene la cámara cuando la app pasa a segundo plano o se bloquea la pantalla. La app mantiene la pantalla encendida mientras transmite y muestra un aviso si la cámara se interrumpe; al volver, la captura se reanuda y se envía un fotograma clave.
- **Cámaras USB (UVC)**: el iPhone no las admite. En **iPad con iPadOS 17** o posterior aparecen como «Cámara USB externa».
- **Instalación**: requiere firmar la app (ver [INSTALACION.md](INSTALACION.md)); con cuenta gratuita caduca a los 7 días.
- **Temperatura**: con 4K o 60 fps durante mucho tiempo, iOS puede reducir el rendimiento o detener la cámara. La app muestra el estado térmico.
- **Multitarea en iPad** (Split View): la cámara no está disponible.
- **NDI**: no incluido.
