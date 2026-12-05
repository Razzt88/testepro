# SmartWallet: qué hacer ahora, paso a paso

Tiempo total: unos 20 minutos. Hazlo en este orden.

## Paso 1. Abrir el artefacto y dar permiso a SaveMoney (2 min)

1. Abre <https://claude.ai/artifact/BXvhAEGzzFy2CBv2wNvHUb> en el navegador, con tu sesión de claude.ai.
2. La página pide permiso para usar **Supabase** y **SaveMoney**: acepta los dos.
3. Abajo, en la tarjeta **Movimientos**, debe decir «SaveMoney al día: …». Si dice que falta
   permiso, toca **Permitir y traer**.
4. Revisa que arriba diga **Diciembre 2026 · 24 nov al 23 dic** y un total cercano a $669.514
   (más lo que hayas gastado desde el 4 de diciembre).

Si algo no calza, escríbele a Claude con una captura.

## Paso 2. Instalar el script de Gmail (8 min)

Usa el archivo `correos/gastos-correo-CON-TOKEN.gs`, que ya trae tu token.

1. Entra a <https://script.google.com> con la cuenta de Gmail donde quieres juntar los correos.
2. Toca **Nuevo proyecto**. Arriba a la izquierda, cambia el nombre a «Gastos por correo».
3. Borra todo el código que aparece y pega el contenido completo de `gastos-correo-CON-TOKEN.gs`.
4. Guarda con el ícono de disquete o con Ctrl+S.
5. En el menú de funciones, junto a **Ejecutar**, elige **instalar** y toca **Ejecutar**.
6. Google pide permisos:
   - **Revisar permisos**, elige tu cuenta.
   - Si aparece «Google no verificó esta app», toca **Configuración avanzada** y luego
     **Ir a Gastos por correo (no seguro)**. Es tu propio script.
   - **Permitir** (leer Gmail y conectarse a un servicio externo).
7. Abajo se abre el **Registro de ejecución**. Debe terminar con «Listo: N enviados, 0 con error».
8. Comprueba que quedó programado: menú izquierdo → **Activadores** (ícono de reloj). Debe haber uno
   de `revisarCorreos` cada 5 minutos.

Desde ahora corre solo. Para ver qué hizo: menú izquierdo → **Ejecuciones**.

## Paso 3. Outlook reenvía a Gmail (4 min)

1. Entra a <https://outlook.live.com> (o Outlook web de tu cuenta).
2. Engranaje → **Correo** → **Reglas** → **+ Agregar nueva regla**.
3. Nombre: «Gastos a Gmail».
4. Condición: **De** → escribe `avisos.info@scotiabank.cl`. Toca **Agregar otra condición** → **De** → `info@mercadopago.cl`.
   Si una regla no acepta dos «De», crea dos reglas.
5. Acción: **Redirigir a** → tu dirección de Gmail. Usa «Redirigir», no «Reenviar».
6. **Guardar**.

En una cuenta de trabajo (Microsoft 365) el reenvío automático hacia afuera puede estar bloqueado
por la empresa. Si no funciona, sáltate este paso.

## Paso 4. iCloud reenvía a Gmail (3 min)

1. Entra a <https://www.icloud.com/mail>.
2. Engranaje (abajo a la izquierda) → **Reglas** → **Agregar una regla**.
3. **Si un mensaje** «es de» `avisos.info@scotiabank.cl` → **Entonces** «Reenviar a» → tu Gmail → **Listo**.
4. Repite con `info@mercadopago.cl`.

## Paso 5. Probar que todo funciona (3 min)

1. Haz un pago pequeño con el iPhone, o una transferencia por Mercado Pago.
2. Espera hasta 5 minutos y toca **Actualizar** (la flecha circular arriba a la derecha) en el artefacto.
3. Lo esperado:
   - **Pago con el iPhone:** aparece **una sola vez**, aunque también llegue el correo del banco.
   - **Transferencia de Mercado Pago:** aparece como «Transferencia a …» con «por correo».
   - Si sale el aviso **«1 correo por revisar»**, el correo llegó pero no se pudo leer el monto.
     Agrégalo desde ahí y avísale a Claude para que ajuste la lectura con ese correo real.

## Paso 6. Dejar al día los gastos fijos (2 min)

En **Cuotas y gastos fijos**, los 9 fijos aparecen por pagar o atrasados, porque en SaveMoney no
tienen pagos enlazados desde septiembre u octubre. Si ya pagaste alguno, tócalo y elige **Marcar pagado**.

## Qué hay en esta carpeta

| Archivo | Para qué |
|---|---|
| `PASOS.md` | Esta guía |
| `README.md` | Cómo funciona todo (orígenes, duplicados, período 24 al 23) |
| `artifact/index.html` | La página del artefacto (copia; la que se usa es la de claude.ai) |
| `supabase/001_savemoney_cuotas_correos.sql` | Todo lo que se creó en Supabase |
| `correos/gastos-correo.gs` | Script de Gmail **sin** token (para guardar o compartir) |
| `correos/gastos-correo-CON-TOKEN.gs` | Script de Gmail **con** token: secreto, no lo compartas |

## Paso 7. Consejero, hormigas y alarma (10 min)

1. **Actualizar el script de Gmail.** En script.google.com, reemplaza todo el código por el nuevo
   `correos/gastos-correo-CON-TOKEN.gs` (trae tu token y tu Gmail para las alarmas). Guarda con Ctrl+S y
   ejecuta **instalar** una vez más. Google puede pedir permiso para **enviar correos**: es para mandarte las alarmas.
2. **Ingreso y presupuesto.** En el artefacto, arriba, toca **Definir ingreso y presupuesto**:
   - Ingreso líquido mensual: lo que te llega a la cuenta.
   - Presupuesto: usa el sugerido por el plan o el tuyo. Sin presupuesto no hay alarmas.
3. **Alarmas.** Al 75 %, 90 % y 100 % del presupuesto, y cuando lo comprometido (lo gastado más las cuotas y
   fijos que faltan) ya lo pase, verás un aviso arriba en el artefacto y te llegará un correo «🔔 …». Activa
   las notificaciones de la app de Gmail en el celular para enterarte al tiro.
4. **Gastos hormiga 🐜.** Se marcan solos (gastos chicos y evitables). Si uno está mal marcado, tócalo y
   elige «Sí, era innecesario» o «No».
5. **Consejo de la semana.** En «Tu consejero», toca **Dame mi consejo de esta semana**. La primera vez
   pide permiso para usar Claude. Puedes hacerle preguntas abajo.

## Paso 8. El consejero también en Claude (opcional, 3 min)

El skill `consejero-finanzas` sirve para conversar con el consejero en Claude, fuera del artefacto.

- **En claude.ai:** Configuración → Capacidades → Skills → **Subir skill** → elige `consejero-finanzas.zip`.
- **En Claude Code:** deja la carpeta `consejero-finanzas` dentro de `.claude/skills/` de tu proyecto.

Después pídele, por ejemplo: «¿cómo voy este mes?» o «¿en qué gasto hormiga se me va más?».
