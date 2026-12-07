# Subir el panel a tu hosting

El sistema ya está **instalado y funcionando** en la base de datos. Lo único que
falta es poner el panel en internet para que el equipo lo abra desde su celular.

Son 10 minutos. No hay que programar nada.

---

## Lo que ya está hecho

| | |
|---|---|
| Base de datos | Proyecto **El Cielo CRM**, en la cuenta de Glamping El Cielo Adventures |
| Tablas | 27, con sus reglas, cálculos y protecciones |
| Protección | Sin iniciar sesión **no se ve nada** (probado: devuelve error 401) |
| Embudos | Cabañas (14 pasos, con tus mensajes reales) y Eventos (7 pasos) |
| Quién entra | `glampingelcieloadventures@gmail.com` y `asistente01sys@gmail.com` |
| Panel | Probado: entra, guarda, recarga y aguanta dos personas a la vez |

---

## Paso 1 · Descarga el archivo

Se llama **panel-el-cielo.zip**. Te lo mando junto con este documento.

## Paso 2 · Entra a tu hosting

1. Abre <https://hpanel.hostinger.com> y entra con tu cuenta.
2. Elige el sitio de El Cielo.
3. Busca **Administrador de archivos** (o *File Manager*).

## Paso 3 · Sube el archivo

1. Dentro del administrador, entra a la carpeta **public_html**.
2. Arriba hay un botón para **subir archivos**. Sube `panel-el-cielo.zip`.
3. Cuando termine, haz clic derecho sobre el zip → **Extraer** (*Extract*).
   Se creará sola una carpeta llamada `panel`.
4. Borra el zip, ya no hace falta.

## Paso 4 · Ábrelo

En el navegador, entra a:

```
tusitio.com/panel
```

(por ejemplo `elcielotamaulipas.org/panel`)

Te va a pedir correo y contraseña. Entra con
`glampingelcieloadventures@gmail.com`.

---

## Si algo no funciona

Abre `tusitio.com/panel/revision.html`. Es una pantalla que revisa sola la
conexión y te dice en español qué está fallando.

**Si dice que no encuentra la base:** revisa que los 4 archivos hayan quedado
dentro de la misma carpeta `panel`, no sueltos ni en subcarpetas.

**Si no te deja entrar:** la contraseña es la que pusiste al crear el usuario en
Supabase, no la de tu Gmail.

---

## Cómo agregar a alguien más del equipo

1. Entra a <https://supabase.com/dashboard/project/nbnfqnrwwzjdgqocbzub/auth/users>
2. Botón **Add user** → **Create new user**.
3. Pon su correo y una contraseña, y marca **Auto Confirm User**.
4. Listo: con eso ya entra al panel.

Para quitarle el acceso a alguien, en esa misma pantalla lo borras. Deja de
entrar de inmediato.

---

## Una cosa importante sobre las contraseñas

Cada persona entra con la suya. Si alguien se va del equipo, borras su usuario y
ya. **No compartan una sola cuenta entre todos**: si la comparten, no se puede
saber quién hizo cada cosa, y el panel firma cada movimiento con el nombre de
quien lo hizo.
