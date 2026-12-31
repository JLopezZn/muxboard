import Foundation

/// El comando `mux`: con él los agentes de un grid se hablan entre sí. Muxboard lo escribe en
/// Application Support y se lo explica al agente que marques como director.
///
/// Los mensajes van a un buzón: un proceso aparte espera a que el panel destino lleve unos segundos
/// sin escribir nada (está libre) y entonces lo pega como un solo bloque y pulsa Enter.
enum Mux {
    /// Carpeta de Muxboard en Application Support.
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Muxboard")
    }

    /// Escribe (o actualiza) el comando y devuelve su ruta.
    @discardableResult
    static func install(tmux: String, root: URL = Mux.root) throws -> URL {
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let file = bin.appendingPathComponent("mux")
        let text = script(tmux: tmux, mailbox: root.appendingPathComponent("buzon").path, path: file.path)
        if (try? String(contentsOf: file, encoding: .utf8)) != text {
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    /// Lo que se le pega al agente al hacerlo director.
    static func briefing(name: String, session: String, peers: [String], mux: String) -> String {
        let m = TmuxScript.quote(mux)
        let others = peers.isEmpty ? "por ahora no hay otros agentes en el grid" : peers.map { "«\($0)»" }.joined(separator: ", ")
        return """
        [Muxboard] Ahora eres el DIRECTOR de este grid.
        Vives en un panel de tmux dentro de Muxboard: grid «\(session)», tu nombre es «\(name)».
        Tus compañeros, cada uno otro agente en su propio panel: \(others).
        Para coordinarlos usa este comando en tu terminal:
          \(m) list                          quiénes son, si están libres, su carpeta y su rama de git
          \(m) read "Agente 1"               ver su pantalla sin interrumpirlo
          \(m) ask "Agente 1" "pregunta"     preguntarle algo y esperar su respuesta
          \(m) send "Agente 1" "instrucción" darle una tarea (o --todos para todos)
        Los mensajes esperan en un buzón hasta que el otro agente esté libre. Si una respuesta tarda, te llega después como mensaje en este panel.
        Antes de actuar pide contexto a quien corresponda; reparte, coordina y verifica el trabajo. Los worktrees comparten el mismo repositorio, así que ves sus ramas desde tu carpeta.
        Contesta solo «Listo, soy director» y sigue con lo que estabas haciendo.
        """
    }

    static let farewell = "[Muxboard] Ya no eres el director de este grid. Sigue con lo tuyo; ya no coordines a los demás agentes."

    // swiftlint:disable line_length
    static func script(tmux: String, mailbox: String, path: String) -> String {
        """
        #!/bin/bash
        # mux: los agentes de un grid de Muxboard se hablan entre sí. Muxboard escribe este archivo; no lo edites.
        TMUX_BIN=\(TmuxScript.quote(tmux))
        MAIL="${MUX_HOME:-\(mailbox)}"
        SELF=\(TmuxScript.quote(path))
        QUIET="${MUX_QUIET:-5}"
        MAXWAIT="${MUX_MAXWAIT:-1800}"
        export LC_ALL=en_US.UTF-8

        die() { printf 'mux: %s\\n' "$*" >&2; exit 1; }
        # Algunos agentes corren los comandos sin las variables de tmux: entonces se usa el servidor
        # por omisión y el panel se busca subiendo por los procesos padre.
        if [ -n "$MUX_SOCK" ]; then SOCK="$MUX_SOCK"; elif [ -n "$TMUX" ]; then SOCK="${TMUX%%,*}"; else SOCK=""; fi
        tm() { if [ -n "$SOCK" ]; then "$TMUX_BIN" -S "$SOCK" "$@"; else "$TMUX_BIN" "$@"; fi; }
        find_pane() {
          local map pid=$$ found
          map=$(tm list-panes -a -F '#{pane_pid} #{pane_id}' 2>/dev/null) || return 0
          while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
            found=$(printf '%s\n' "$map" | awk -v p="$pid" '$1 == p { print $2; exit }')
            [ -n "$found" ] && { printf '%s' "$found"; return 0; }
            pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
          done
        }
        ME="${MUX_PANE:-$TMUX_PANE}"
        [ -n "$ME" ] || ME=$(find_pane)
        # Para contestar basta el número de la pregunta: se sabe a quién se le hizo.
        if [ -z "$ME" ] && { [ "$1" = reply ] || [ "$1" = responder ]; } && [ -f "$MAIL/preguntas/${2#\\#}/para" ]; then
          ME=$(cat "$MAIL/preguntas/${2#\\#}/para")
        fi
        if [ -z "$ME" ]; then
          tm list-sessions >/dev/null 2>&1 || die "no puedo conectarme a tmux desde aquí. Si tu agente corre los comandos en una sandbox, corre este fuera de ella."
          die "solo funciona dentro de un panel de un grid de Muxboard."
        fi
        SESSION=$(tm display-message -p -t "$ME" '#{session_name}' 2>/dev/null) || die "no encontré tu panel ($ME)."
        mkdir -p "$MAIL/cola" "$MAIL/preguntas" || die "no pude crear el buzón en $MAIL."
        LOG="$MAIL/registro.tsv"

        name_of() {
          local n
          n=$(tm display-message -p -t "$1" '#{@agent}' 2>/dev/null)
          if [ -n "$n" ]; then printf '%s' "$n"; else printf 'Panel %s' "$1"; fi
        }
        MYNAME=$(name_of "$ME")
        lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
        panes() { tm list-panes -s -t "=$SESSION" -F '#{pane_id}'; }

        resolve() {
          local want="$1" id found="" count=0
          case "$want" in
            %*)
              [ "$(tm display-message -p -t "$want" '#{session_name}' 2>/dev/null)" = "$SESSION" ] || die "no hay un panel $want en este grid."
              printf '%s' "$want"; return 0 ;;
          esac
          for id in $(panes); do
            if [ "$(lower "$(name_of "$id")")" = "$(lower "$want")" ]; then found="$id"; count=$((count + 1)); fi
          done
          [ "$count" = 1 ] && { printf '%s' "$found"; return 0; }
          [ "$count" = 0 ] && die "no hay ningún agente llamado «${want}» en este grid. Mira los nombres con: \\"$SELF\\" list"
          die "hay $count agentes llamados «${want}»; usa su id de panel (sale en \\"$SELF\\" list)."
        }

        state() {
          local last now
          last=$(tm display-message -p -t "$1" '#{pane_last_output_time}' 2>/dev/null) || { echo cerrado; return; }
          now=$(date +%s)
          if [ -n "$last" ] && [ "$last" != 0 ] && [ $((now - last)) -lt "$QUIET" ]; then echo trabajando; else echo libre; fi
        }

        flat() { printf '%s' "$1" | tr '\\n\\t' '  ' | cut -c1-160; }
        log() { printf '%s\\t%s\\t%s\\t%s\\t%s\\t%s\\n' "$(date +%s)" "$ME" "$MYNAME" "$1" "$2" "$(flat "$3")" >> "$LOG"; }
        limit() {
          local since n
          since=$(( $(date +%s) - 60 ))
          n=$(awk -F '\\t' -v s="$since" -v me="$ME" '$1 >= s && $2 == me' "$LOG" 2>/dev/null | wc -l | tr -d ' ')
          [ "${n:-0}" -lt "${MUX_LIMIT:-20}" ] || die "mandaste demasiados mensajes en el último minuto; espera un poco."
        }

        # Deja el texto en el buzón del panel; otro proceso lo entrega cuando el panel esté libre.
        enqueue() {
          local f
          f=$(mktemp "$MAIL/cola/mensaje.XXXXXX") || die "no pude escribir en el buzón."
          printf '%s' "$2" > "$f"
          MUX_PANE="$ME" MUX_SOCK="$SOCK" nohup "$SELF" __entregar "$1" "$f" >/dev/null 2>&1 &
        }

        deliver() {
          local p="$1" f="$2" lock="$MAIL/cola/${1#%}.lock" waited=0 pid b
          until mkdir "$lock" 2>/dev/null; do
            pid=$(cat "$lock/pid" 2>/dev/null)
            if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then rm -rf "$lock"; continue; fi
            sleep 1
          done
          echo $$ > "$lock/pid"
          trap 'rm -rf "$lock"' EXIT
          while :; do
            tm display-message -p -t "$p" '#{pane_id}' >/dev/null 2>&1 || { rm -f "$f"; exit 0; }
            [ "$(state "$p")" = libre ] && break
            waited=$((waited + 1))
            [ "$waited" -ge "$MAXWAIT" ] && break
            sleep 1
          done
          b="mux-$$"
          tm load-buffer -b "$b" "$f" && tm paste-buffer -p -d -b "$b" -t "$p"
          sleep 0.2
          tm send-keys -t "$p" Enter
          rm -f "$f"
          # Que el agente empiece a trabajar antes de entregarle el siguiente mensaje.
          sleep 2
        }

        text_of() { if [ "$*" = "-" ]; then cat; else printf '%s' "$*"; fi; }

        usage() {
          cat <<EOF
        mux: habla con los otros agentes de tu grid de Muxboard (grid «${SESSION}», tú eres «${MYNAME}»).
          "$SELF" whoami                       quién eres y en qué grid estás
          "$SELF" list                         los agentes del grid, si están libres, su carpeta y su rama
          "$SELF" read AGENTE [--lineas N]     lo último que hay en su pantalla, sin interrumpirlo
          "$SELF" send AGENTE "texto"          le deja un mensaje (usa --todos en vez de AGENTE para todos)
          "$SELF" ask AGENTE "pregunta"        le pregunta y espera su respuesta (--espera SEGUNDOS, 100 por omisión)
          "$SELF" reply ID "respuesta"         contesta la pregunta #ID que te hicieron
        AGENTE es el nombre del panel (sale en list) o su id, como %3. Con "-" como texto se lee de la entrada.
        Los mensajes esperan en un buzón a que el otro agente esté libre.
        EOF
        }

        cmd="${1:-ayuda}"
        [ $# -gt 0 ] && shift
        case "$cmd" in
          __entregar) deliver "$@" ;;
          whoami|yo)
            role=$(tm display-message -p -t "$ME" '#{@role}' 2>/dev/null)
            echo "Eres «${MYNAME}» ($ME) en el grid «${SESSION}» de Muxboard${role:+. Rol: $role}." ;;
          list|lista)
            echo "Grid «${SESSION}». Tú eres «${MYNAME}» ($ME)."
            for id in $(panes); do
              IFS=$'\\t' read -r cmdname dir role <<<"$(tm display-message -p -t "$id" '#{pane_current_command}\t#{pane_current_path}\t#{@role}')"
              branch=$(git -C "$dir" branch --show-current 2>/dev/null)
              mark=""
              [ "$id" = "$ME" ] && mark=" (tú)"
              [ -n "$role" ] && mark="$mark ($role)"
              echo "- $(name_of "$id")$mark [$id] · $(state "$id") · $cmdname · ${branch:+rama $branch · }$dir"
            done ;;
          read|leer)
            lines=60; who=""
            while [ $# -gt 0 ]; do
              case "$1" in
                --lineas|--lines|-n) lines="$2"; shift 2 ;;
                *) who="$1"; shift ;;
              esac
            done
            [ -n "$who" ] || die "¿de quién? Uso: \\"$SELF\\" read AGENTE"
            case "$lines" in ''|*[!0-9]*) die "--lineas necesita un número." ;; esac
            p=$(resolve "$who") || exit 1
            tm capture-pane -p -J -t "$p" -S "-$lines" | awk '{ a[NR] = $0; if ($0 ~ /[^[:space:]]/) last = NR } END { for (i = 1; i <= last; i++) print a[i] }' ;;
          send|enviar)
            [ $# -ge 2 ] || die "Uso: \\"$SELF\\" send AGENTE \\"texto\\""
            who="$1"; shift
            text=$(text_of "$@")
            [ -n "$text" ] || die "falta el mensaje."
            if [ "$who" = "--todos" ] || [ "$who" = "--all" ]; then
              targets=""
              for id in $(panes); do [ "$id" != "$ME" ] && targets="$targets $id"; done
              [ -n "$targets" ] || die "no hay otros agentes en el grid."
            else
              targets=$(resolve "$who") || exit 1
              [ "$targets" != "$ME" ] || die "ese eres tú."
            fi
            limit
            for p in $targets; do
              enqueue "$p" "[mensaje de $MYNAME] $text
        (Para contestarle: \\"$SELF\\" send \\"$MYNAME\\" \\"…\\")"
              log "$(name_of "$p")" mensaje "$text"
              echo "Mensaje para «$(name_of "$p")» en su buzón ($(state "$p")); se entrega cuando esté libre."
            done ;;
          ask|preguntar)
            wait="${MUX_ASK_WAIT:-100}"; who=""
            if [ "$1" = "--espera" ] || [ "$1" = "--wait" ]; then wait="$2"; shift 2; fi
            [ $# -ge 2 ] || die "Uso: \\"$SELF\\" ask AGENTE \\"pregunta\\""
            case "$wait" in ''|*[!0-9]*) die "--espera necesita un número de segundos." ;; esac
            who="$1"; shift
            text=$(text_of "$@")
            [ -n "$text" ] || die "falta la pregunta."
            p=$(resolve "$who") || exit 1
            [ "$p" != "$ME" ] || die "ese eres tú."
            limit
            to=$(name_of "$p")
            id=$((RANDOM % 9000 + 1000))
            while ! mkdir "$MAIL/preguntas/$id" 2>/dev/null; do id=$((RANDOM % 9000 + 1000)); done
            d="$MAIL/preguntas/$id"
            printf '%s' "$ME" > "$d/de"
            printf '%s' "$p" > "$d/para"
            printf '%s' "$MYNAME" > "$d/nombre"
            touch "$d/esperando"
            enqueue "$p" "[pregunta #$id de $MYNAME] $text
        (Responde con: \\"$SELF\\" reply $id \\"tu respuesta\\")"
            log "$to" pregunta "$text"
            echo "Le pregunté a «${to}» (#$id). Esperando su respuesta…"
            for _ in $(seq "$wait"); do
              [ -f "$d/respuesta" ] && break
              sleep 1
            done
            rm -f "$d/esperando"
            if [ -f "$d/respuesta" ]; then
              echo "Respuesta de «${to}»:"
              cat "$d/respuesta"; echo
              rm -rf "$d"
            else
              echo "«${to}» aún no responde (puede estar ocupado). Cuando conteste, su respuesta te llegará como mensaje en tu panel."
            fi ;;
          reply|responder)
            [ $# -ge 2 ] || die "Uso: \\"$SELF\\" reply ID \\"respuesta\\""
            id="${1#\\#}"; shift
            text=$(text_of "$@")
            d="$MAIL/preguntas/$id"
            case "$id" in ''|*[!0-9]*) die "el ID es el número de la pregunta, como 4821." ;; esac
            [ -d "$d" ] || die "no hay ninguna pregunta #$id pendiente."
            asker=$(cat "$d/nombre")
            printf '%s' "$text" > "$d/respuesta.tmp" && mv "$d/respuesta.tmp" "$d/respuesta"
            if [ ! -f "$d/esperando" ]; then
              enqueue "$(cat "$d/de")" "[respuesta de $MYNAME a tu pregunta #$id] $text"
              rm -rf "$d"
            fi
            log "$asker" respuesta "$text"
            echo "Respuesta enviada a «${asker}»." ;;
          ayuda|help|-h|--help) usage ;;
          *) usage; exit 1 ;;
        esac
        """
    }
}
