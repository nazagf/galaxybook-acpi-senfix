# Reparar ACPI — Samsung Galaxy Book 750XFG

Workaround para un bug de firmware de Samsung que inunda el log del kernel con
errores ACPI y rompe las notificaciones térmicas del Embedded Controller.

*English version: [README.md](README.md)*

## El problema

```
ACPI BIOS Error (bug): Could not resolve symbol [\_SB.PC00.LPCB.H_EC._QF1.SEN1], AE_NOT_FOUND
ACPI Error: Aborting method \_SB.PC00.LPCB.H_EC._QF1 due to previous error (AE_NOT_FOUND)
```

Aparece ~60 veces por día. Equipo afectado:

| | |
|---|---|
| Modelo | SAMSUNG 750XFG |
| BIOS | `P10CFL.031.250901.HQ` (2025-09-01) |
| Kernel | 7.1.3-arch2-2 (verificado también en 7.1.4-arch1-1) |

## Causa raíz

El método `_QF1` del Embedded Controller (handler del query 0xF1 del EC) hace:

```asl
Method (_QF1, 0, NotSerialized)
{
    Notify (SEN1, 0x90)    // <-- SEN1 no existe
    Stall (0x0A)
    Notify (SEN2, 0x90)
    Stall (0x0A)
    Notify (SEN3, 0x90)
    Stall (0x0A)
}
```

Pero los dispositivos que realmente existen en ese mismo scope se llaman **SNS**, no **SEN**:

```
\_SB.PC00.LPCB.H_EC.SNS1    INTC1046:00    thermal_zone0
\_SB.PC00.LPCB.H_EC.SNS2    INTC1046:01    thermal_zone1
\_SB.PC00.LPCB.H_EC.SNS3    INTC1046:02    thermal_zone3
```

**Es un typo en el firmware de Samsung.** Los sensores existen y funcionan; el
firmware los llama por un nombre equivocado. `0x90` es `INT3403_THERMAL_EVENT`,
la notificación de cambio de temperatura de DPTF.

## Impacto real

Las tres zonas tienen `policy = user_space` y `polling_delay = 0`, o sea que
**dependen exclusivamente de notificaciones**. Hay un consumidor real
(`thermald --adaptive` corriendo), así que cada evento térmico del EC se
descarta y el trip point pasivo de 90 °C nunca se dispara por evento.

Matiz: thermald hace su propio polling vía sysfs, así que pierde reactividad,
no visibilidad. La protección crítica (PROCHOT por hardware, control del
ventilador por el EC) es independiente del OS. No hay riesgo térmico.

Nota aparte: `SNS3` reporta 0.05 °C — sensor no poblado o roto. Eso es de
Samsung y no lo arregla este workaround.

## Por qué no se arregla por otras vías

| Vía | Estado |
|---|---|
| Actualizar la BIOS | No hay update. `fwupdmgr` no reporta nada; Samsung no publica en LVFS. |
| Flashear desde una VM KVM | Imposible. La VM no ve el chip SPI real ni el DMI del host. |
| Override de DSDT por initrd | Bloqueado: `acpi_table_upgrade` se deshabilita con Secure Boot activo. |
| Enmascarar el GPE del EC | Rompería batería, teclas de función y eventos de tapa. |
| **SSDT vía acpi_configfs** | **Viable** — ver abajo. |

## La solución

Arch no activa kernel lockdown con Secure Boot (`/sys/kernel/security/lockdown`
= `[none]`), así que `acpi_configfs` puede cargar tablas ACPI en runtime aunque
el override por initrd esté bloqueado.

`senfix.asl` crea tres alias `SEN1→SNS1`, `SEN2→SNS2`, `SEN3→SNS3`. Como ACPI
resuelve nombres en tiempo de ejecución (por eso el error se repite en vez de
aparecer una sola vez al boot), los `Notify` posteriores encuentran los
dispositivos correctos.

## Riesgo

La tabla se carga **en RAM**. No toca firmware, initramfs, bootloader ni disco.
Un reboot revierte todo, siempre. No hay forma de quedar peor de manera
permanente.

El SSDT no define `Method`, `OperationRegion`, handlers ni dispositivos nuevos
— solo tres `Alias` a objetos que ya existen. Es de las cosas más inertes que
se pueden inyectar en un namespace ACPI. `acpi_load_table()` además valida
checksum, signature, longitud y parseo del AML antes de instalar: el fallo por
defecto es rechazo limpio, no crash.

Un oops es posible pero muy improbable. El peor caso realista es "no funcionó".

## Uso

```bash
sync                  # guardá todo antes
./apply.sh          # carga la tabla (pide sudo)
./verify.sh        # estado actual + conteo de errores
```

Esperá ~30 min y volvé a correr `./verify.sh`. Si el conteo de errores
`SEN1` quedó en 0, funcionó.

Para revertir: `sudo reboot`. No confíes en `rmdir` sobre configfs — no
descarga la tabla del namespace de forma confiable.

### Persistencia

Sólo después de haber verificado que funciona **y** reiniciado al menos una vez
sin problemas:

```bash
sudo install -Dm644 senfix.aml /etc/acpi/senfix.aml   # la unit lee de acá
sudo cp acpi-senfix.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now acpi-senfix.service
```

El `.aml` tiene que estar en `/etc/acpi/` sí o sí: la unit tiene un
`ConditionPathExists` sobre esa ruta y si falta **no falla, se saltea en
silencio**. Verificá con `systemctl status acpi-senfix` que diga
`active (exited)` y no `condition failed`.

## Resultado

Confirmado el 24/07/2026, kernel 7.1.4-arch1-1, primer arranque con la unit de
systemd activa.

La tabla se carga sola en el boot:

```
[ 8.997653] ACPI: Host-directed Dynamic ACPI Table Load:
[ 8.997676] ACPI: SSDT ... 000103 (v02 NAZA SENFIX 00000001 INTL 20251212)
```

Conteo de errores `SEN1` por arranque:

| Boot | Duración | Errores | Fix |
|---|---|---|---|
| −2 | 5617 min | 180 | no |
| −1 | 4 min | 4 | no |
| 0 | 57 min | **0** | **sí** |

El boot −1 es el control útil: sin el fix, los errores caían a los 40 s, 55 s,
97 s y 178 s. Con el fix, cero en 57 minutos. Proyectando esa tasa serían ~57
esperados; incluso con la tasa conservadora del boot −2 (0.032/min) serían ~2.

Como ACPI resuelve nombres en runtime, la ausencia de errores **es** la prueba
de que los alias están en el namespace: si `SEN1` no existiera, cada `_QF1`
seguiría abortando. No hace falta volcar el namespace (Arch no compila
`CONFIG_ACPI_DEBUGGER`, así que tampoco se podría).

### Ventana de exposición

El EC se inicializa a los 4.26 s y el SSDT se carga a los 8.99 s. Hay ~4.7 s en
los que un `_QF1` todavía fallaría. En la práctica no importa: el error más
temprano registrado en cualquier boot fue a los 40 s. No vale la pena adelantar
la unit a `sysinit.target`.

### Qué lo puede romper a futuro

Nada de esto es urgente, pero si algún día la unit aparece en `failed`, es por
una de estas tres:

- **Update de BIOS que arregle el typo.** Si Samsung publica un fix, `SEN1` va a
  existir de verdad y el `Alias` va a chocar (`AE_ALREADY_EXISTS`). La carga se
  rechaza y la unit queda en `failed`. En ese caso el workaround ya no hace
  falta: `systemctl disable --now acpi-senfix`.
- **Que Arch active kernel lockdown.** `acpi_configfs` dejaría de poder cargar
  tablas. Chequear `/sys/kernel/security/lockdown`.
- **Que se borre `/etc/acpi/senfix.aml`.** Ahí no falla: se saltea en silencio.
  Por eso `verify.sh` chequea eso explícitamente.

Los updates de kernel **no** son un riesgo: el SSDT es AML, no un módulo. No se
recompila ni se firma, y `acpi_configfs` es una interfaz estable.

## Errores ACPI que quedan y no son de este bug

Después del fix el log sigue mostrando esto. Son bugs distintos, todos de boot,
ninguno se repite en runtime. Documentados acá para no volver a investigarlos:

| Mensaje | Qué es |
|---|---|
| `\_SB.UBTC.RUCC` AE_NOT_FOUND | `_PLD`/`_UPC` de los puertos USB-C. Cosmético. |
| `\_TZ.ETMD` AE_NOT_FOUND en `\_SB.IETM._OSC` | DPTF/INT3400. Una vez al boot. |
| `SAM0429:00: failed to execute CSFI (0xff)` | Ver abajo. |

Los dos `CSFI` son del driver `samsung_galaxybook` sondeando features que este
modelo no tiene: retroiluminación de teclado y USB charging. El firmware
contesta "no la tengo" y el driver la saltea correctamente. El ruido viene de
que `galaxybook_acpi_method()` usa `dev_err` para un sondeo de capacidad.

No confundir con el input device `Samsung Galaxy Book Camera Lens Cover`: ese
**funciona**. Es `block_recording` (bloqueo por software de cámara y micrófono),
que el driver reporta reusando el evento `SW_CAMERA_LENS_COVER`. No tiene nada
que ver con una tapa física.

## Archivos

| Archivo | Qué es |
|---|---|
| `senfix.asl` | Fuente del SSDT (3 alias + comentarios) |
| `senfix.aml` | Compilado con `iasl` — 259 bytes |
| `apply.sh` | Carga la tabla paso a paso, con chequeos |
| `verify.sh` | Estado térmico y conteo de errores |
| `acpi-senfix.service` | Unit de systemd para persistencia |
| `baseline.txt` | Estado térmico **previo** al cambio. No tocar: es el registro del "antes". |
| `post-fix-state.txt` | Estado **posterior**, con el fix activo y persistente. |

Recompilar tras editar el `.asl`: `iasl senfix.asl`

## Referencias

- El typo está en el DSDT, offset ~112116 del disassembly (`iasl -d`)
- `int3403_thermal.c`: `#define INT3403_THERMAL_EVENT 0x90`
- El driver `samsung_galaxybook` no tiene relación con este bug

## Licencia

MIT — ver [LICENSE](LICENSE).

Proyecto independiente, sin afiliación ni aval de Samsung Electronics. "Samsung"
y "Galaxy Book" se mencionan solo para identificar el hardware afectado. El
fragmento de `_QF1` se cita con fines de documentación e interoperabilidad.
