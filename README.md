---
type: guide
title: Muxboard
description: App de macOS para crear y abrir sesiones tmux con varios agentes.
resource: muxboard/README.md
tags: [tmux, agentes, macos, local]
timestamp: 2026-12-29T12:00:00-06:00
---

# Muxboard

App nativa (SwiftUI) para armar sesiones tmux multiagente.

Requiere macOS 14+, `tmux` (`brew install tmux`) y las Command Line Tools (`xcode-select --install`). La primera compilación descarga SwiftTerm con Swift Package Manager.

```
./build.sh   # compila e instala "Muxboard.app" en el Escritorio
./test.sh    # prueba la app y la generación de sesiones en un tmux aislado
```

### Actualizar

La copia instalada con `build.sh` recuerda la carpeta de su código. El botón **↓** junto al de tema (o **Muxboard → Buscar actualizaciones…**) revisa GitHub al abrir y cada 30 minutos; si hay cambios se pone azul con el número de commits. Al aceptar, baja los cambios (solo fast-forward), ejecuta `build.sh` para reinstalar la app donde está y ofrece reiniciarla; tus sesiones de tmux siguen corriendo. No actualiza si el código tiene cambios sin commit. Si el código está en una carpeta protegida (Descargas, Documentos, Escritorio), macOS puede pedir permiso para que Muxboard la lea.

## Uso

### Espacio de trabajo

Abre Muxboard desde el escritorio. En **Espacio de trabajo**:

1. Pulsa **+** en Proyectos y elige una carpeta. Cambia de proyecto con un clic; quitarlo de la lista no borra archivos. El icono de VS Code abre ese proyecto en una ventana nueva de Visual Studio Code, si está instalado.
2. Usa **Archivos** para consultar código o **Cambios** para ver el diff de Git, incluidos cambios preparados y sin preparar. El visor es de solo lectura y muestra texto UTF-8 de hasta 2 MB; no sustituye un editor.
3. En **Selecciona un grid**, elige una sesión tmux activa para verla y usarla a la derecha. **Abrir sesión guardada** conecta una existente o crea una guardada en la app.
4. Cambiar de proyecto no cambia ni reinicia los agentes. Al cambiar a **Sesiones**, la terminal se desconecta, pero la sesión seleccionada se reconecta al regresar. Cerrar la app tampoco detiene los agentes en tmux.

#### Sesiones que siguen corriendo

Borrar una sesión de la lista no cierra su tmux, a menos que lo pidas: si está corriendo, Muxboard pregunta si quieres terminarla o dejarla viva. Las que siguen vivas sin estar guardadas aparecen en **Sesiones → Corriendo sin guardar**, con **Terminar…** (pide confirmación). En el selector del Espacio de trabajo los grids se agrupan en *Guardadas*, *Corriendo sin guardar* y *Otras sesiones de tmux* (las que no creó Muxboard; esas nunca se tocan).

#### Worktrees por proyecto

La flecha junto a cada proyecto despliega sus worktrees. Sirve para cualquier proyecto:

- **Proyecto que es un repo:** muestra su rama principal y sus worktrees. **Nuevo worktree…** pide el nombre de la rama (se usa si ya existe; si no, se crea desde la rama actual) y lo crea en `<proyecto>.worktrees/<rama>`, junto al proyecto.
- **Carpeta con varios repos:** muestra **Tareas** y **Repos**. **Nueva tarea…** crea la misma rama en los repos que marques, todos juntos en `<proyecto>.worktrees/<rama>/<repo>`; un agente en esa carpeta trabaja en todos sin tocar `main`. El **+** de un repo crea una tarea solo con ese repo. Si un repo falla, no se deja nada a medias.

**Crear desde:** por defecto la rama nueva sale de `develop` (o `main` si el repo no tiene develop), no de la rama en la que esté el repo. También puedes elegir «Rama actual de cada repo» u «Otra rama…». Antes de crear se hace `git fetch` de `origin` y se usa `origin/<rama>` si existe, para salir de lo más reciente; si no hay red, se usa la copia local y te avisa. La rama nueva no sigue a develop, así que `git pull` no te trae develop por accidente. Si la rama que escribes ya existe (local o en origin), se usa tal cual.

**Al día con origin, como en VS Code:** cada repo y worktree que sigue a una rama remota muestra la ruedita de sincronizar con **N↓** (commits por bajar) y **M↑** (commits sin subir). La app hace `git fetch` sola cada 3 minutos. Haz clic en la ruedita: si hay algo por bajar hace pull; si no, busca cambios en origin en ese momento. Gira mientras trabaja. El pull solo avanza si no hace falta merge; si la rama local y la remota se separaron, o el pull chocaría con cambios sin commit, se niega y te explica por qué. Si hay un agente trabajando en esa carpeta te pide confirmación. En una tarea, ↓N suma sus repos y el pull se hace en todos.

Haz clic en un worktree o tarea para ver sus archivos y cambios, o arrástralo a un cuadro del grid para asignarle un agente. **●&nbsp;N** indica archivos con cambios sin commit y el icono verde de terminal que hay un agente trabajando ahí. Con clic derecho: abrir en VS Code, mostrar en Finder o borrar. Borrar se niega si hay cambios sin commit o un agente en esa carpeta, y siempre conserva la rama y sus commits.

La flecha del visor de archivos lo reduce a una barra estrecha para dejar más espacio al grid; usa la flecha opuesta para volver a abrirlo. Al seleccionar un archivo o cambio, el visor se abre automáticamente.

Con un grid activo, pulsa **Añadir agente** y elige su nombre, proyecto y comando. Se abre un panel nuevo sin reiniciar los anteriores. Si la sesión está guardada en Muxboard, el agente se agrega también a su configuración; en sesiones tmux externas el cambio solo queda en la sesión activa.

En los grids de Muxboard, el símbolo **◦** junto al nombre señala que el panel lleva 30 segundos sin mostrar salida. Desaparece al aparecer nueva salida: es una señal de silencio, no una confirmación de que el agente terminó. Requiere una versión de tmux que proporcione `pane_last_output_time`.

Para quitar un agente activo, haz clic dentro de su panel y pulsa **Borrar agente** sobre el grid. Aparecerá una confirmación en ese mismo lugar; revisa el nombre y pulsa **Sí, borrar**. Se cierra el panel y se termina su proceso; los demás agentes siguen corriendo. El último panel del grid no se puede borrar desde ahí; usa **Terminar sesión** en **Sesiones** si quieres cerrarla completa. Cuando el panel corresponde a una configuración guardada, también se quita de esta; si no se puede identificar o guardar, la app avisa para que la revises.

Para crear un grid sin salir del espacio de trabajo, pulsa **Nueva sesión**, ponle nombre y elige una plantilla. Arrastra un proyecto de la lista a un cuadro: elige únicamente el nombre y el agente y pulsa **Asignar**; la carpeta se toma automáticamente del proyecto. También puedes hacer clic en un cuadro para configurarlo manualmente o elegir **Terminal libre**. **Guardar** conserva el borrador y **Guardar y abrir** inicia los agentes en la app. Cerrar el constructor conserva el borrador en **Sesiones**. Allí también puedes hacer clic en los cuadros o soltarles carpetas para configurarlos.

El panel Cambios muestra cambios pendientes del repositorio Git que contiene la carpeta seleccionada; no compara ramas. Los archivos sin seguimiento se muestran como texto nuevo. Un reinicio de la Mac termina las sesiones tmux.

Busca archivos por nombre en el proyecto seleccionado: se muestran hasta 100 resultados y se excluye `.git`. Arrastra archivos o carpetas desde Finder, la lista de proyectos, el árbol o los resultados hasta un agente del grid para pegar su ruta sin enviarla; pulsa Enter cuando quieras. Se rechazan rutas con caracteres de control.

La app usa el tema oscuro por defecto; el botón de sol/luna cambia entre oscuro y claro. En la terminal integrada, el modo claro aplica un filtro visual que también modifica los colores e imágenes de los programas, sin cambiar su configuración ni la de tmux. En los diffs, las adiciones se muestran en azul con `+` y las eliminaciones en naranja con `−`, sin depender solo del color.

El visor colorea de forma sencilla palabras reservadas, cadenas y comentarios en formatos comunes como TypeScript, JavaScript, Swift, Python y JSON, además de reglas de `.gitignore`. Se adapta al tema claro u oscuro; los formatos no reconocidos y archivos grandes se muestran como texto normal.

### Sesiones

1. **Nueva** crea una sesión. Ponle nombre y carpeta.
2. Elige una plantilla o divide/quita paneles en el grid; arrastra los divisores para cambiar el tamaño.
3. Selecciona cada panel y define nombre, comando (vacío = terminal libre) y carpeta (vacía = la de la sesión).
4. **Guardar** (⌘S) o **Abrir sesión** (⌘↩), que guarda y abre Terminal con el grid.

Si la sesión ya está corriendo (punto verde), puedes conectarte o reiniciarla. Cerrar la ventana de Terminal no mata la sesión; usa **Terminar sesión** (o `Ctrl+b d` para solo desconectarte).

### Agregar paneles a una sesión corriendo

Divide un panel en el grid y pulsa **Aplicar cambios en vivo**. Los agentes actuales no se reinician.

- Cambiar el comando o carpeta de un panel existente requiere reiniciar la sesión.
- Quitar un panel en la app no lo cierra en tmux (`Ctrl+b x` para cerrarlo); los paneles sobrantes quedan en una franja inferior.
- En sesiones no creadas por la app, los paneles existentes se emparejan por nombre y luego por orden.

**Comandos:** en **Usar un agente… → Editar comandos…** puedes agregar, editar, reordenar y eliminar los comandos del menú. **Guardar este comando…** añade el del panel actual. Editar un comando guardado no cambia los paneles que ya lo usan.

**Modo oscuro** (activado por defecto) usa un perfil de Terminal propio ("Muxboard NN") solo en la ventana de la sesión. **Fondo** elige entre sólido (por defecto), 95, 90 u 80 % de opacidad. La primera vez que se usa cada nivel, Terminal importa el perfil (puede parpadear una ventana). Para aplicar un cambio a una sesión corriendo: **Abrir sesión → Conectarme sin cambios**.

**Recientes** (junto a cada carpeta) lista las carpetas usadas; se guardan al elegirlas o al guardar/abrir la sesión. La ✕ la quita de la lista sin borrar la carpeta.

En Terminal.app anterior a la versión 460 (sin color de 24 bits), la app conecta como `nsterm-256color` para que tmux convierta los colores. Un `tmux attach` manual desde esa Terminal puede verse con colores incorrectos.

**Worktrees en VS Code:** la extensión de [`vscode/`](vscode/README.md) usa tus sesiones guardadas como grid de cada worktree.

Las sesiones se guardan en `~/Library/Application Support/Muxboard/sessions.json`.

Muxboard antes se llamaba **Agent Grid**. La primera vez que se abre copia las sesiones de `~/Library/Application Support/AgentGrid` y las preferencias (carpetas recientes, comandos, proyectos) de la versión anterior; los datos originales no se tocan.
