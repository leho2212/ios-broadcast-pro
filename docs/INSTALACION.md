# Instalación en el iPhone

Apple solo permite instalar apps firmadas. GitHub Actions genera un archivo **`BroadcastPro-sin-firmar.ipa`**
(pestaña *Actions* › última ejecución › artefacto `BroadcastPro-ipa`, o la versión preliminar
«ultima-compilacion» en *Releases*). Hay que firmarlo con una de estas opciones:

## Opción A: Windows o Mac con Sideloadly (cuenta de Apple gratuita)

1. Instala [Sideloadly](https://sideloadly.io) en el PC y conecta el iPhone por cable.
2. Arrastra `BroadcastPro-sin-firmar.ipa` a Sideloadly, escribe tu Apple ID y pulsa *Start*.
3. En el iPhone: *Ajustes › General › VPN y gestión de dispositivos* › confía en tu Apple ID.
4. iOS 16 o posterior: activa *Ajustes › Privacidad y seguridad › Modo de desarrollador* y reinicia.

Con una cuenta gratuita la firma **caduca a los 7 días**: hay que repetir el paso 2 (los ajustes de la app se conservan).

## Opción B: Mac con Xcode (cuenta gratuita, también 7 días)

1. Sigue [COMPILACION.md](COMPILACION.md) para generar el proyecto.
2. En Xcode: *Signing & Capabilities* › elige tu equipo (tu Apple ID) y cambia el *Bundle Identifier* si Xcode lo pide.
3. Conecta el iPhone y pulsa ▶︎.

## Opción C: cuenta Apple Developer de pago (99 USD/año)

La firma dura un año y permite distribuir por **TestFlight** a otros iPhone del equipo. Se puede
automatizar en GitHub Actions añadiendo el certificado y el perfil como secretos (no configurado aún).

## Primer arranque

La app pide permiso para **cámara**, **micrófono** y **red local**. Los tres son necesarios; si se deniega
la red local, vMix no podrá recibir la señal. Se pueden cambiar después en *Ajustes › Broadcast Pro*.
