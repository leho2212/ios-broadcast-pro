# Requisitos de red

- **Wi-Fi de 5 GHz** o adaptador **Ethernet USB-C / Lightning** (aparece como «Ethernet»). Con 8 Mb/s, una Wi-Fi saturada provoca cortes; SRT los recupera dentro de la latencia configurada.
- El iPhone y el PC con vMix en la **misma red** (o unidos por una VPN como WireGuard, Tailscale o ZeroTier).
- Puertos: SRT el elegido (UDP); RTSP 8554 TCP más puertos UDP altos si se usa RTSP por UDP; RTP el puerto par y los tres siguientes (UDP).

## Datos móviles

La app **no bloquea** los datos móviles ni la VPN. Solo se niega a empezar si no hay ninguna red. Muestra avisos:

- **Destino privado por datos móviles**: si la IP de vMix es privada (192.168.x.x, 10.x.x.x, 172.16–31.x.x) y el iPhone solo tiene datos móviles, el paquete no llegará. Soluciones: VPN, o la IP pública del PC con el puerto redirigido en su router (SRT Caller).
- **CGNAT**: con datos móviles, vMix normalmente no puede conectarse al iPhone (RTSP o SRT Listener), porque el operador comparte la IP pública. Usa SRT Caller, Wi-Fi o una VPN.
- **Otra subred**: si la IP de vMix no está en la red Wi-Fi/Ethernet del iPhone, se avisa por si es un error de escritura.

iOS decide por qué interfaz sale cada conexión con su tabla de rutas (incluidas las de una VPN activa).
