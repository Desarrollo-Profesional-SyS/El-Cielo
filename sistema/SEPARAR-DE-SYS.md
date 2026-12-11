# Dejar El Cielo completamente aparte de SyS

*11 de diciembre de 2026. Esto es lo que revisé hoy, uno por uno, y qué falta
para que no quede nada compartido.*

---

## Lo que YA está aparte (no hay que hacer nada)

### La base de datos ✅
Entré a revisarla. Tu Supabase tiene **una sola organización**, se llama
**"Glamping El Cielo Adventures"**, y adentro hay exactamente dos proyectos:

- **El Cielo CRM** — el de verdad, el que usa el panel
- **El Cielo PRUEBAS** — el de pruebas, donde ensayo antes de tocar el real

**No hay ni un proyecto de SyS ahí.** Ni comparte nada. Esto ya nació
separado y está bien.

### Los datos ✅
Todos los leads, reservaciones, pagos, cabañas y proveedores viven sólo en
ese proyecto. Nada se comparte con ningún otro sistema.

### El hosting ✅
Me confirmaste que la cuenta de Hostinger donde vive `elcielotamaulipas.org`
es **sólo de El Cielo**, no tiene páginas de SyS. Entonces el sitio y el
dominio ya están aparte y no hay nada que mudar.

### El código ✅ (lo acabo de limpiar)
Busqué en todos los archivos cualquier rastro de SyS. Encontré dos, los dos
invisibles para quien usa el sistema, y ya los quité:

- Un comentario de programación que decía "dpsys-style", en las siete páginas
  del sitio.
- El correo `asistente01sys` como texto de ejemplo en un campo del panel.

No cambia nada de lo que ves en pantalla, así que **no necesitas volver a
subir nada por esto**.

---

## Lo que SÍ está mezclado

Lo que une a los dos negocios **no está en el código**: está en *a nombre de
quién están las cuentas*. Son dos cosas, y las dos se arreglan con el mismo
movimiento: sacar el repositorio de ahí.

### 1. El repositorio de GitHub 🔴 lo más importante

El código está en **github.com/Desarrollo-Profesional-SyS/El-Cielo**, o sea
colgando de la cuenta personal de GitHub de SyS. Y además **es público**:
cualquiera en internet lo puede ver.

Hoy sólo está publicado el sitio web (28 archivos), que de todas formas es
público. **El panel, la base de datos y los documentos nunca se subieron**,
así que por ahora no hay nada tuyo expuesto.

Pero ojo con esto: si algún día se suben los 50 commits que tengo guardados
aquí a ese repositorio tal como está, **se volverían públicos tu panel
completo, el diseño de tu base de datos y tus políticas internas**. No se
filtrarían contraseñas (eso está cuidado), pero sí quedaría a la vista cómo
funciona tu negocio por dentro.

Por eso lo correcto no es sólo moverlo: es moverlo **y ponerlo privado**.

### 2. La contraseña del hosting vive en una cuenta de SyS 🔴

Dentro de ese repositorio hay un automatismo que sube el sitio a Hostinger
solo. Para eso guarda ahí tres datos: el servidor FTP, el usuario y
**la contraseña**.

O sea: **la contraseña de tu hosting está guardada en una cuenta de GitHub
que no es tuya.** Eso hay que mudarlo también.

### 3. Esta misma herramienta 🟡

Estas sesiones de trabajo corren con la cuenta `rosbel@dpsys.com.mx`, que es
de SyS. Si quieres separación total de verdad, El Cielo necesitaría su propia
cuenta. Es la menos urgente de las tres, pero te la digo para que la sepas.

---

## Y una cosa que tú tienes que decidir

En el panel hay **dos personas con acceso**:

| Correo | Papel | Último acceso |
|---|---|---|
| `glampingelcieloadventures@gmail.com` | Dueño, todos los permisos | 11 de diciembre |
| `asistente01sys@gmail.com` | Asistente | 8 de diciembre |

El segundo correo trae "sys" en el nombre y **está activo**: alguien lo usó
hace tres días.

**Decidiste dejarlo tal cual por ahora**, y está bien: el correo sólo es la
llave con la que esa persona entra, no conecta a El Cielo con nada de SyS.
Los datos que ve y lo que puede hacer dependen de sus permisos en el panel,
no de cómo se llame su Gmail.

Si más adelante quieres cambiárselo por uno de El Cielo, es de cinco
minutos: me pasas el correo nuevo, le doy los mismos permisos y apago el
viejo. La persona no pierde nada.

---

## Los pasos, en orden

### Paso 1 · Crear la cuenta de GitHub de El Cielo

1. Entra a **https://github.com/signup** (si ya estás dentro con la de SyS,
   abre una ventana de incógnito).
2. Usa el correo **`glampingelcieloadventures@gmail.com`**, el mismo del
   panel. Así todo queda bajo el mismo correo del negocio.
3. De nombre de usuario algo como **`elcielotamaulipas`** o
   **`glampingelcielo`**.
4. Confirma el correo.

Es gratis y no necesitas pagar nada.

### Paso 2 · Crear el repositorio nuevo

1. Ya dentro de la cuenta nueva, botón **+** arriba a la derecha →
   **New repository**.
2. Nombre: **`El-Cielo`**
3. **MUY IMPORTANTE**: marca **Private** (privado), no Public.
4. **No** marques nada de "Add a README", "Add .gitignore" ni licencia.
   Déjalo completamente vacío.
5. **Create repository**.

### Paso 3 · Pasarme el acceso y yo subo todo

Dime el nombre de usuario que escogiste y yo te digo exactamente qué hacer
para que pueda subir los 50 commits con todo el historial. Son dos opciones:

- **La fácil**: agregas a `ventasauxiliar4ec-code` como colaborador con
  permiso de escritura en el repositorio nuevo (Settings → Collaborators →
  Add people), yo subo todo, y luego lo quitas si quieres.
- **La que no depende de nadie**: te mando el archivo
  `el-cielo-codigo-completo.bundle` (ya lo tengo listo, trae los 50 commits
  y las dos ramas) y lo subes tú desde tu computadora con dos comandos que
  te paso.

### Paso 4 · Mudar las contraseñas del hosting

En el repositorio **nuevo**: Settings → Secrets and variables → Actions →
**New repository secret**, y crear estos tres con los datos de tu hPanel de
Hostinger:

- `FTP_SERVER`
- `FTP_USERNAME`
- `FTP_PASSWORD`

> ⚠️ Esas contraseñas **no me las mandes por aquí**. Las escribes tú directo
> en GitHub, que es donde deben vivir.

Y después, en el repositorio **viejo** (el de SyS): Settings → Secrets →
borra esos tres. Y de paso, en Hostinger, **cámbiale la contraseña a esa
cuenta de FTP**, porque estuvo guardada en una cuenta que no es tuya.

### Paso 5 · Apagar el repositorio viejo (el último)

Cuando ya esté todo arriba en el nuevo y lo hayas visto funcionando, en el
viejo: Settings → hasta abajo → **Archive this repository** (lo congela,
nadie le puede escribir) o **Delete this repository** (lo borra de plano).

Yo te recomiendo **archivarlo** la primera semana, por si algo. Después lo
borras tranquilo.

---

## Resumen de una línea

De las cinco cosas que podrían estar mezcladas, **cuatro ya están limpias**
(base de datos, datos, código y hosting). Queda **una sola**: sacar el
repositorio de la cuenta de SyS, y de paso dejar de tener la contraseña de
tu hosting guardada en una cuenta ajena.
