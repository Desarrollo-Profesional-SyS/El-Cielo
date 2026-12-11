# Guardar el código en GitHub

*11 de diciembre de 2026*

## Qué está pasando

Todo el código de El Cielo está guardado aquí, en esta sesión, con **41
"commits"** (41 momentos guardados, uno por cada cambio importante que hemos
hecho). El repositorio al que deberían ir es:

**https://github.com/Desarrollo-Profesional-SyS/El-Cielo**

El problema es que la cuenta con la que esta sesión entra a GitHub
(`ventasauxiliar4ec-code`) **sólo tiene permiso de lectura** en ese
repositorio. Lo comprobé hoy: GitHub responde `push: false`. Puede leer, no
puede escribir.

Nada de esto afecta a tu sistema: el panel y la página del cliente ya están
funcionando y la base de datos ya está actualizada. GitHub sería el respaldo
del código, por si algún día hay que recuperarlo o alguien más le mete mano.

---

## Camino A — Darle permiso a esta cuenta (lo más rápido)

Esto lo tiene que hacer quien sea **dueño o administrador** de la
organización `Desarrollo-Profesional-SyS` en GitHub.

1. Entra a **https://github.com/Desarrollo-Profesional-SyS/El-Cielo**
2. Arriba, pestaña **Settings** (Configuración).
3. En el menú de la izquierda: **Collaborators and teams**
   (Colaboradores y equipos).
4. Botón verde **Add people** (Agregar personas).
5. Escribe: **`ventasauxiliar4ec-code`**
6. En el nivel de permiso elige **Write** (Escritura). *No hace falta
   Admin.*
7. **Add** y listo.

Luego avísame aquí y yo subo los 41 commits de una vez. Toma un minuto.

> Si prefieres que no quede con acceso permanente, dímelo cuando ya haya
> subido todo y lo quitas igual de fácil desde esa misma pantalla.

---

## Camino B — Subirlo tú desde tu computadora

Si prefieres no darle acceso a nadie, yo te mando un archivo ZIP con **todo
el código y todo su historial**, y tú lo subes. Necesitas tener instalado
Git en tu computadora.

1. Pídeme el ZIP (te lo mando aquí mismo).
2. Descomprímelo en una carpeta de tu computadora.
3. Abre la terminal **dentro de esa carpeta**.
4. Pega esto, línea por línea:

   ```
   git remote set-url origin https://github.com/Desarrollo-Profesional-SyS/El-Cielo
   git push -u origin claude/funny-hamilton-675z52
   ```

5. Te va a pedir tu usuario y contraseña de GitHub. Ojo: GitHub ya no acepta
   la contraseña normal; pide un **token**. Si te lo pide, sigue el Camino C.

---

## Camino C — Si GitHub te pide un token

1. Entra a **https://github.com/settings/tokens**
2. **Generate new token** → **Generate new token (classic)**.
3. Ponle un nombre (por ejemplo "El Cielo desde mi compu"), una
   caducidad (90 días está bien) y palomea la casilla **`repo`**.
4. **Generate token** y **cópialo inmediatamente** (sólo se ve una vez).
5. Cuando la terminal te pida la contraseña, pega ese token.

---

## Camino D — No usar GitHub

Es una opción válida. El respaldo lo puedo seguir mandando como ZIP cada vez
que cambiemos algo, y tú lo guardas en Google Drive o donde prefieras. Es
menos cómodo para programar, pero para respaldar funciona igual de bien.

---

## Mi recomendación

El **Camino A**. Son seis clics para quien administre la organización y
después todo queda automático: cada vez que trabajemos, el código sube solo
y tú no tienes que hacer nada.
