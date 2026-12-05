# Mis gastos Wallet

Libreta de gastos personal: un artefacto en claude.ai que lee y escribe en Supabase
(proyecto `dvshjgnrqednkoemfjxu`, tabla `public.gastos`).

## De dónde llegan los gastos

| Origen | Cómo llega | `origen` |
|---|---|---|
| Pago con el iPhone (Wallet) | Atajo de iOS → `POST /rest/v1/gastos` con el token `x-gasto-token` | `wallet` |
| Correos del banco y de Mercado Pago | Gmail (y lo reenviado desde Outlook e iCloud) → Apps Script → `rpc/registrar_correo` | `correo` |
| SaveMoney (app y WhatsApp) | El artefacto lo lee con el conector de SaveMoney y llama a `private.importar_savemoney` | `savemoney` |
| A mano, cuotas y gastos fijos | El artefacto | `manual` |

**Período de facturación:** igual que SaveMoney, del 24 al 23 (`ajustes.periodo.inicio = 24`).
El período «Diciembre» va del 24 de noviembre al 23 de diciembre. Al sincronizar se copia el día
de inicio que tenga la cuenta en SaveMoney.

## Sin duplicados

- **Wallet + correo del banco** (pagar con el celular genera las dos señales): mismo monto dentro de
  ±30 minutos → queda uno solo, el de Wallet (trae mejor el comercio). Funciona en los dos órdenes:
  si el correo llega primero, el pago de Wallet lo reemplaza (`gastos_wallet_dedup`).
- **El mismo correo en Gmail, Outlook e iCloud:** mismo monto dentro de ±30 minutos → `duplicado`.
  El mismo Message-ID nunca se procesa dos veces.
- **SaveMoney + lo que ya estaba** (por ejemplo, un pago de Wallet que también anotaste por WhatsApp):
  mismo monto, ±1 día → se enlazan (`savemoney_id`) en vez de duplicarse.

**Gastos fijos que se cobran solos** (Claude, ChatGPT, iCloud, gimnasio, plan celular…): si un cobro
que llega por correo o por Wallet trae el nombre del servicio (o una palabra de `recurrentes.palabras`,
como `anthropic` u `openai`) con un monto parecido, o el monto casi exacto cerca del día de cobro, queda
enlazado a ese gasto fijo y el artefacto lo muestra pagado.

Remitentes reales: Scotiabank escribe desde `avisos.info@scotiabank.cl` y Mercado Pago desde
`info@mercadopago.cl`. Un correo de ellos que trae un monto pero no se pudo clasificar queda «por revisar».

Todos los correos quedan en `public.correos` con su `estado` (`gasto`, `duplicado`, `ignorado`,
`no_entendido`). Los `no_entendido` aparecen en el artefacto como «correos por revisar».

## Instalar la lectura de correos

### 1. Script en Gmail

1. Abre <https://script.google.com>, **Proyecto nuevo**, y ponle de nombre «Gastos por correo».
2. Borra lo que trae y pega `correos/gastos-correo.gs`. En `TOKEN` va el token del script de Gmail
   (no es el mismo del atajo del iPhone).
3. Guarda, elige la función **instalar** y toca **Ejecutar**. Google pide permiso para leer Gmail y
   conectarse a un servicio externo: acéptalo (es tu propio script).
4. Desde ahí corre solo cada 5 minutos. En **Ejecuciones** ves qué mandó y qué respondió Supabase
   (`gasto`, `duplicado`, `ignorado`, `no_entendido`, `repetido`).

### 2. Reenviar Outlook a Gmail

Outlook.com → **Configuración** → **Correo** → **Reglas** → **Agregar nueva regla**:

- Condición: **De** contiene `scotiabank.cl`. Agrega otra condición **De** con `mercadopago.com`.
- Acción: **Redirigir a** tu dirección de Gmail. «Redirigir» conserva el remitente original y es
  mejor que «Reenviar».

### 3. Reenviar iCloud a Gmail

iCloud.com → **Mail** → engranaje → **Reglas** → **Agregar una regla**:

- Si un mensaje **es de** `scotiabank.cl`, **reenviar a** tu Gmail. Repite la regla para `mercadopago.com`.

No pasa nada si el mismo aviso llega a más de un buzón: se cuenta una vez.

## Archivos

- `supabase/001_savemoney_cuotas_correos.sql`: esquema, lectura de correos, sincronización con SaveMoney y reglas contra duplicados.
- `correos/gastos-correo.gs`: Apps Script para Gmail (sin el token).
- `artifact/index.html`: la página del artefacto.
