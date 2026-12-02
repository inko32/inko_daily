__inko_detect_tmp() {
  local candidate

  if [[ -n "${INKO_TMP:-}" ]]; then
    mkdir -p -- "$INKO_TMP" 2>/dev/null
    [[ -w "$INKO_TMP" ]] && { print -r -- "$INKO_TMP"; return 0; }
  fi

  if [[ -n "${TERMUX_VERSION:-}" || "${PREFIX:-}" == *com.termux* ]]; then
    for candidate in "${PREFIX:+$PREFIX/tmp}" "${TERMUX_CACHE_DIR:-}" "$HOME/.cache/tmp"; do
      [[ -z "$candidate" ]] && continue
      mkdir -p -- "$candidate" 2>/dev/null
      [[ -w "$candidate" ]] && { print -r -- "$candidate"; return 0; }
    done
  fi

  if [[ -d /tmp && -w /tmp ]]; then
    print -r -- /tmp
    return 0
  fi

  candidate="$HOME/.cache/tmp"
  mkdir -p -- "$candidate" 2>/dev/null
  print -r -- "$candidate"
}

_tmp="$(__inko_detect_tmp)"

__inko_detect_pkg_manager() {
  if [[ -n "${TERMUX_VERSION:-}" || "${PREFIX:-}" == *com.termux* ]] \
     && command -v pkg &>/dev/null; then
    print -r -- pkg
    return 0
  fi

  local mgr
  for mgr in pacman apt; do
    command -v "$mgr" &>/dev/null && { print -r -- "$mgr"; return 0; }
  done
  return 1
}

# user command: which package manager is in use?
pkgmgr() {
  # fall back to live detection when $_pkg_mgr was never set
  local mgr="${_pkg_mgr:-$(__inko_detect_pkg_manager)}"
  if [[ -n "$mgr" ]]; then
    print -P "package manager: %F{green}${mgr}%f"
  else
    print -P "package manager: %F{yellow}unknown%f (no pkg/pacman/apt found)"
    return 1
  fi
}


# system summary, shown at startup
sysinfo() {
  # Termux vendored kernels can have absurdly long -r strings; cap at 20 chars
  local os_kernel="$(uname -s) ${$(uname -r)[1,20]} $(uname -m)"
  local mem_info=$(free -m | awk 'NR==2{printf "%.1fG/%.0fG (%d%%%)", $3/1024, $2/1024, ($3/$2)*100}')
  local up_time=$(uptime -p | sed 's/up //; s/ hours\?/h/g; s/ minutes\?/m/g; s/ days\?/d/g; s/,//g')
  local zsh_ver="zsh ${ZSH_VERSION}"

  # Termux: /sys/class/power_supply is unreadable without root, skip probe
  local d bat_dir=""
  if [[ -z "${TERMUX_VERSION:-}" && "${PREFIX:-}" != *com.termux* ]]; then
    for d in /sys/class/power_supply/BAT*; do
      # -r guards against permission errors on locked-down systems
      [[ -d "$d" && -r "$d/capacity" && -r "$d/status" ]] && bat_dir="$d" && break
    done
  fi

  local bat_str="N/A"
  if [[ -n "$bat_dir" ]]; then
    local cap=$(< "$bat_dir/capacity")
    local p_status="$(< "$bat_dir/status")"
    local s="${p_status:l}"
    p_status=$([[ "$s" == *discharging* ]] && echo "Discharging" || echo "AC Connected")
    bat_str="${cap}%%[$p_status]"
  fi

  print -P "${os_kernel} | Memory: ${mem_info} | Uptime: ${up_time}"
  print -P "${zsh_ver} | Locale: ${LANG:-en_US.UTF-8} | Battery: ${bat_str}"
}

# rainbow-ify stdin or args
minilolcat() {
  { (( $# > 0 )) && echo "$@" || cat } | awk '
  BEGIN { pi = 3.14; freq = 0.12; amplitude = 60; base_brightness = 190} {
      for (i = 1; i <= length($0); i++) {
          r = int(sin(freq * (NR + i) + 0) * amplitude + base_brightness);
          g = int(sin(freq * (NR + i) + 2 * pi / 3) * amplitude + base_brightness);
          b = int(sin(freq * (NR + i) + 4 * pi / 3) * amplitude + base_brightness);
          printf "\033[38;2;%d;%d;%dm%s\033[0m", r, g, b, substr($0, i, 1);
      }
      printf "\n";
  }'
}

# Linux only (sudo + zram)
zramfs() {
  local mount_point="${_tmp:-/tmp}/zramfs"
  case "$1" in
    mount)
      local size="24G"
      local zram_dev
      zram_dev=$(sudo zramctl --find --size "${size}") && \
      sudo mkfs.ext4 -O ^has_journal "${zram_dev}" && \
      sudo mkdir -p "${mount_point}" && \
      sudo mount -o noatime,discard "${zram_dev}" "${mount_point}" && \
      sudo chown -R "$USER:$USER" "${mount_point}" && \
      echo "mounted ${zram_dev} (${size}) to ${mount_point}"
      ;;
    unmount)
      local zram_dev
      zram_dev=$(findmnt -n -o SOURCE "${mount_point}") && \
      sudo umount "${mount_point}" && \
      sudo zramctl --reset "${zram_dev}" && \
      echo "reset done: ${zram_dev}"
      ;;
    *)
      echo "Usage: zramfs {mount|unmount}"
      ;;
  esac
}


# NOTE: typeset needs -g inside functions, else the vars become locals
__inko_env_setup() {
  local d

  local -a user_bin_dirs=(
    "$HOME/.local/bin"
    "$HOME/bin"
  )

  # (Oa) = reversed, so the first dir listed wins
  for d in ${(Oa)user_bin_dirs}; do
    [[ -d "$d" ]] && PATH="$d:$PATH"
  done

  typeset -gU path  # -U dedupes; zsh ties path <-> PATH
  export PATH

  local -a user_lib_dirs=(
    "$HOME/.local/lib"
    "$HOME/.local/lib64"
  )
  local -a user_pkg_dirs=(
    "$HOME/.local/lib/pkgconfig"
    "$HOME/.local/share/pkgconfig"
  )

  # zsh doesn't tie these pairs by default; -T ties them
  typeset -gTU LD_LIBRARY_PATH ld_library_path
  for d in ${(Oa)user_lib_dirs}; do
    [[ -d "$d" ]] && LD_LIBRARY_PATH="$d${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  done
  export LD_LIBRARY_PATH

  typeset -gTU PKG_CONFIG_PATH pkg_config_path
  for d in ${(Oa)user_pkg_dirs}; do
    [[ -d "$d" ]] && PKG_CONFIG_PATH="$d${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  done
  export PKG_CONFIG_PATH
}

# warn on missing tools, offer fix_zshrc_deps via the detected pkg manager
__inko_deps_check() {
  local -a missing=()
  local mgr="${_pkg_mgr:-}"

  local -a cmds=()

  # per-manager extras/remaps; branches fall through (;&) into the base list
  local -A pkg_name
  case "$mgr" in
    pacman)
      cmds+=(atuin paccache)
      pkg_name=(
        nc        openbsd-netcat
        paccache  pacman-contrib
        rg        ripgrep
      )
      ;&
    apt)
      # atuin/starship not in older apt repos; guard: pacman falls through too
      [[ "$mgr" == apt ]] && pkg_name=(
        nc        netcat-openbsd
        rg        ripgrep
        fd        fd-find
      )
      ;&
    pkg)
      # Termux: same as apt, no sudo; guard: same reason
      [[ "$mgr" == pkg ]] && pkg_name=(
        nc        netcat
        rg        ripgrep
      )
      ;&
    *)
      # base tools: package name == command name on every manager
      cmds+=(git curl starship zoxide bat eza
        nc # required by termbin tb
        bun which fd rg # required by pi
      )
      ;;
  esac

  local cmd
  for cmd in "${cmds[@]}"; do
    command -v "$cmd" &>/dev/null && continue
    # Debian/Ubuntu name the bat binary 'batcat'
    [[ "$mgr" == (apt|pkg) && "$cmd" == bat ]] && command -v batcat &>/dev/null && continue
    # Debian/Ubuntu name the fd binary 'fdfind'
    [[ "$mgr" == apt && "$cmd" == fd ]] && command -v fdfind &>/dev/null && continue
    missing+=("${pkg_name[$cmd]:-$cmd}")   # fallback: package name = command name
  done

  # drop any stale alias from a previous source (deps may be fixed by now)
  unalias fix_zshrc_deps 2>/dev/null

  [[ ${#missing[@]} -eq 0 ]] && return 0

  print -P "%F{yellow}[WARN] Missing terminal efficiency tools detected: ${missing[*]}%f"

  case "$mgr" in
    pacman)
      print -P "%F{cyan}Run fix_zshrc_deps to automatically install them.%f"
      alias fix_zshrc_deps="
        print 'Installing missing components via pacman...';
        sudo pacman -S --needed ${missing[*]} && {\
          print 'Done. Reloading ~/.zshrc...';\
          INKO_NO_MOTD=1 source ~/.zshrc;\
        }
      "
      ;;
    apt)
      print -P "%F{cyan}Run fix_zshrc_deps to automatically install them.%f"
      alias fix_zshrc_deps="
        print 'Installing missing components via apt...';
        sudo apt update && sudo apt install -y ${missing[*]} && {\
          print 'Done. Reloading ~/.zshrc...';\
          INKO_NO_MOTD=1 source ~/.zshrc;\
        }
      "
      ;;
    pkg)
      print -P "%F{cyan}Run fix_zshrc_deps to automatically install them.%f"
      alias fix_zshrc_deps="
        print 'Installing missing components via pkg...';
        pkg install -y ${missing[*]} && {\
          print 'Done. Reloading ~/.zshrc...';\
          INKO_NO_MOTD=1 source ~/.zshrc;\
        }
      "
      ;;
    *)
      print "Please install the dependencies manually."
      ;;
  esac
}

__inko_inputrc_init() {
  set colored-completion-prefix on
  set colored-stats on
  set show-all-if-ambiguous on
  set revert-all-at-newline on
}

__inko_plugins_load() {
  # sudo pacman -S starship zoxide atuin
  (( $+commands[atuin] ))    && source <(atuin init zsh) # --disable-up-arrow
  (( $+commands[starship] )) && source <(starship init zsh)
  (( $+commands[zoxide] ))   && source <(zoxide init zsh)

  mkdir -p "$ZSH_CUSTOM_PLUGIN_DIR"
  autoload -U compinit && compinit -d "${ZSH_CUSTOM_PLUGIN_DIR}/.zcompdump"
  (( $+commands[atuin] )) && atuin config set inline_height_shell_up_key_binding 6

  autoload -U select-word-style
  select-word-style bash

  local -r autosuggest_file="${ZSH_CUSTOM_PLUGIN_DIR}/zsh-autosuggestions/zsh-autosuggestions.zsh"
  local -r syntax_highlight_file="${ZSH_CUSTOM_PLUGIN_DIR}/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"

  local -i failed=0
  [[ -f "$autosuggest_file" ]]       && source "$autosuggest_file"       || failed=1
  [[ -f "$syntax_highlight_file" ]]  && source "$syntax_highlight_file"  || failed=1

  ZSH_AUTOSUGGEST_STRATEGY=(history completion)
  ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=8'  # dark gray

  if (( failed )); then
    # fix_zsh_plugin clones via git — deps fix must run first if git is missing
    if (( ! $+commands[git] )); then
      print -P "%F{yellow}[WARN] zsh plugins missing, but git is too — run %F{cyan}fix_zshrc_deps%f%f %F{yellow}first%f"
      return 0
    fi
    print -P "%F{yellow}[WARN] zsh plugins missing, run: %F{cyan}fix_zsh_plugin%f%f"

    alias fix_zsh_plugin="
      print 'fixing zsh plugins...';
      mkdir -p '${ZSH_CUSTOM_PLUGIN_DIR}';

      [[ ! -d '${ZSH_CUSTOM_PLUGIN_DIR}/zsh-autosuggestions' ]] && \
        git clone https://github.com/zsh-users/zsh-autosuggestions.git '${ZSH_CUSTOM_PLUGIN_DIR}/zsh-autosuggestions';

      [[ ! -d '${ZSH_CUSTOM_PLUGIN_DIR}/zsh-syntax-highlighting' ]] && \
        git clone https://github.com/zsh-users/zsh-syntax-highlighting.git '${ZSH_CUSTOM_PLUGIN_DIR}/zsh-syntax-highlighting';

      print 'fix complete. Reloading ~/.zshrc...';
      INKO_NO_MOTD=1 source ~/.zshrc
    "
  fi
}

__inko_aliases_init() {
  bindkey "\e[1;5C" forward-word      # Ctrl + Right
  bindkey "\e[1;5D" backward-word     # Ctrl + Left
  bindkey '^H' backward-kill-word
  # bindkey '^W' backward-kill-word # builtin, not useful
  # bindkey '^U' backward-kill-line # builtin
  # bindkey '^K' kill-line # builtin
  # bindkey '^A' beginning-of-line # builtin
  # bindkey '^E' end-of-line # builtin

  # bindkey '^[[A' history-search-backward
  # bindkey '^[OA' history-search-backward

  alias sudo='sudo '

  if command -v eza &>/dev/null; then
    alias ls='eza -al --color=always --group-directories-first --icons=always' # preferred listing
    alias la='eza -a --color=always --group-directories-first --icons=always'  # all files and dirs
    alias ll='eza -l --color=always --group-directories-first --icons=always'  # long format
    alias lt='eza -aT --color=always --group-directories-first --icons=always' # tree listing
    alias l.="eza -a | grep -e '^\.'"                                          # show only dotfiles
  else
    alias ls='ls -l --color=auto'
    alias ll='ls -alFh'
  fi

  alias ip='ip -color=auto -human-readable -pretty'
  alias df='df --human-readable --print-type'
  alias du='du --total --human-readable --summarize'
  alias grep='grep --color=auto'

  alias svba='source .venv/bin/activate'
  alias make="make -j$(nproc)"
  alias ninja="ninja -j$(nproc)"
  alias n="ninja"

  [[ -z "${aliases[tb]}" ]] && alias tb="nc termbin.com 9999" # cat << 'EOF' | tb
  alias c="clear"

  alias pi=__inko_pi # pi coding agent (ephemeral bun install, see __inko_pi)

  # cachyos fish useful
  alias tarnow='tar -acf '
  alias untar='tar -zxvf '
  alias wget='wget -c '
  alias psmem='ps auxf | sort -nr -k 4 '
  alias psmem10='ps auxf | sort -nr -k 4 | head -10 '
  alias ..='cd ..'
  alias ...='cd ../..'
  alias ....='cd ../../..'
  alias .....='cd ../../../..'
  alias ......='cd ../../../../..'
  alias dir='dir --color=auto'
  alias vdir='vdir --color=auto'
  alias fgrep='fgrep --color=auto'
  alias egrep='egrep --color=auto'
  alias hw='hwinfo --short'                                   # hardware info

  alias jctl="journalctl -p 3 -xb" # get the error messages from journalctl

  case "${_pkg_mgr:-}" in
    pacman)
      # Arch Linux exclusive
      alias rmpkg="sudo pacman -Rsn"
      alias cleanch="sudo pacman -Scc"
      alias rmpaccache="sudo paccache -rk 1 && sudo rm -rf /var/cache/pacman/pkg/download-*" # pacman-contrib
      alias fixpacman="sudo rm /var/lib/pacman/db.lck"
      # alias update="sudo pacman -Syu"
      alias cleanup="sudo pacman -Rns \$(pacman -Qtdq)"           # cleanup orphaned packages
      alias big="expac -H M '%m\t%n' | sort -h | nl"              # sort installed packages by size in MB
      alias gitpkg='pacman -Q | grep -i "\-git" | wc -l'          # count -git packages
      alias rip="expac --timefmt='%Y-%m-%d %T' '%l\t%n %v' | sort | tail -200 | nl" # recent installed packages
      ;;
    apt)
      # Debian / Ubuntu
      alias update="sudo apt update && sudo apt upgrade"
      alias rmpkg="sudo apt remove --purge"
      alias cleanup="sudo apt autoremove --purge"
      alias big="dpkg-query -Wf '\${Installed-Size}\t\${Package}\n' | sort -n | tail -50" # largest installed packages (KB)
      ;;
    pkg)
      # Termux: no sudo, pkg wraps apt
      alias update="pkg update && pkg upgrade"
      alias rmpkg="pkg uninstall"
      alias cleanup="pkg autoremove"
      alias big="dpkg-query -Wf '\${Installed-Size}\t\${Package}\n' | sort -n | tail -50"
      ;;
    *)
      print -P "%F{red}[WARN] no known package manager detected (pkg/pacman/apt), package aliases like update, rmpkg will not work! %f"
      ;;
  esac
}

# pi coding agent: ephemeral bun install under $_tmp
# flags: --fresh, --tmp=<dir>, --usage
__inko_pi() {
  emulate -L zsh

  local package_name="@earendil-works/pi-coding-agent"
  local binary_name="pi"
  local base_tmp_dir="${_tmp:-/tmp}/zramfs_inkodaily/pi_runner"
  local force_clean=false

  local -a passthrough_args=()
  local arg
  for arg in "$@"; do
    case "$arg" in
      --fresh)  force_clean=true ;;
      --tmp=*)  base_tmp_dir="${arg#*=}" ;;
      --usage)
        print "Usage: pi [--fresh] [--tmp=<dir>] [--usage] [additional ${binary_name} arguments...]"
        return 0
        ;;
      *) passthrough_args+=("$arg") ;;
    esac
  done

  local npm_prefix_dir="${base_tmp_dir}/npm_prefix"
  local npm_cache_dir="${base_tmp_dir}/npm_cache"
  local install_log="${base_tmp_dir}/install.log"
  local node_bin="${npm_prefix_dir}/node_modules/.bin"
  local js_bin="${node_bin}/${binary_name}"

  if (( ! $+commands[bun] )); then
    print -P "%F{red}❌ Error: 'bun' is not installed or not in PATH.%f" >&2
    return 1
  fi

  if [[ "$force_clean" == true && -d "$base_tmp_dir" ]]; then
    rm -rf "$base_tmp_dir"
  fi

  if [[ ! -f "$js_bin" ]]; then
    print "==> Initializing ${binary_name} runtime environment..."
    mkdir -p "$npm_prefix_dir" "$npm_cache_dir"

    if ! bun add "$package_name" \
        --cwd "$npm_prefix_dir" \
        --cache-dir "$npm_cache_dir" \
        --ignore-scripts \
        --no-save > "$install_log" 2>&1; then
      print -P "%F{red}❌ Error: Installation failed! See ${install_log}%f" >&2
      return 1
    fi
  fi

  if [[ ! -f "$js_bin" ]]; then
    print -P "%F{red}❌ Error: '${binary_name}' binary not found at ${js_bin}. See ${install_log}%f" >&2
    return 1
  fi

  ln -sf "$(command -v bun)" "${npm_prefix_dir}/${binary_name}"
  PATH="$node_bin:$PATH" "${npm_prefix_dir}/${binary_name}" "$js_bin" "${passthrough_args[@]}"
}


__inko_main() {
  [[ -z "${ZSH_VERSION:-}" || $- != *i* ]] && return 0

  # interactive-only from here; probe once, deps_check/aliases_init reuse it
  typeset -g _pkg_mgr
  _pkg_mgr="$(__inko_detect_pkg_manager)"

  export ZSH_CUSTOM_PLUGIN_DIR="${HOME}/.local/share/${USER}_zsh/plugins"
  # fastfetch -l none -s os:kernel:memory:uptime:battery:locale

  __inko_env_setup
  __inko_deps_check
  __inko_inputrc_init
  __inko_plugins_load
  # INKO_NO_MOTD=1 is set by the fix_* aliases when they auto-reload
  [[ -n "${INKO_NO_MOTD:-}" ]] || sysinfo | minilolcat
  __inko_aliases_init

  # p10k instant prompt (unused — starship instead). if re-enabled: keep near
  # the top of ~/.zshrc, no stdout output below it. run `p10k configure`.
  # if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  #   source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
  # fi
  # [[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh
}

__inko_main


: << 'arch_zshplugin_installed'
# zsh
# zsh-autosuggestions
# zsh-completions
# zsh-history-substring-search
# zsh-syntax-highlighting
# zsh-theme-powerlevel10k
arch_zshplugin_installed

: << 'pam.d_configuration_for_fprint'
paru -S pam-fprint-grosshack
// /etc/pam.d/sudo
2| auth sufficient pam_fprintd_grosshack.so

sudo cp /usr/lib/pam.d/polkit-1 /etc/pam.d/polkit-1
// /etc/pam.d/polkit-1
2| auth       sufficient   pam_fprintd.so
pam.d_configuration_for_fprint


: << 'ETC_FILES_MODIFIED'
fstab
group
passwd
gshadow
shadow
shells
limine-entry-tool.conf
limine-snapper-sync.conf
mkinitcpio.conf
pacman.conf
hostname
/etc/pam.d/system-auth
/etc/pam.d/sudo

/etc/conf.d/snapper
/etc/plymouth/plymouthd.conf
/etc/default/limine
/etc/default/locale     // run locale.gen
/etc/udev/rules.d/

ufw
/etc/systemd/system/zramplayground.service

ETC_FILES_MODIFIED

: << 'zsh_static_builder'
mkdir -p /tmp/alpine-zsh-build && cd /tmp/alpine-zsh-build

LATEST_URL=$(curl -s https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/x86_64/ | grep -oE 'href="(alpine-minirootfs-[0-9.]+--?x86_64\.tar\.gz)"' | sed -E 's/href="([^"]+)"/\1/' | tail -n 1)

curl -LO "https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/x86_64/${LATEST_URL}"
sudo tar -xzf alpine-minirootfs-*.tar.gz

APK_FILE=$(curl -s https://dl-cdn.alpinelinux.org/alpine/latest-stable/main/x86_64/ | grep -oE 'href="([^"]*apk-tools-static[^"]*\.apk)"' | sed -E 's/href="([^"]+)"/\1/' | tail -n 1)

sudo curl -LO "https://dl-cdn.alpinelinux.org/alpine/latest-stable/main/x86_64/${APK_FILE}"

sudo tar -xzf apk-tools-static-*.apk sbin/apk.static
sudo chmod +x sbin/apk.static
sudo mv sbin/apk.static sbin/apk
# rm -rf sbin/apk.static apk-tools-static-*.apk

sudo cp /etc/resolv.conf etc/resolv.conf

sudo mount --bind /dev dev/
sudo mount --bind /dev/pts dev/pts

sudo chroot . /bin/sh

--

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

/sbin/apk update
/sbin/apk add build-base git ncurses-static autoconf automake sed

git clone --depth=1 https://github.com/zsh-users/zsh.git
cd zsh

./Util/preconfig

./configure --disable-dynamic LDFLAGS="-static -no-pie" CFLAGS="-no-pie"

make -j$(nproc)

ldd Src/zsh

make DESTDIR=/tmp/zsh-package install

zsh_static_builder

: << 'suffering_time_shift_after_windows'
timedatectl: -> RTC in local TZ: no # this is good.
Windows cmd (Administrator):
> reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" ^
/v RealTimeIsUniversal /t REG_DWORD /d 1 /f
# it's a windows shit so fix it in windows.
suffering_time_shift_after_windows

# man page (level 0: must be exported so child processes like man can see it)
export MANROFFOPT="-c"
export MANPAGER="sh -c 'col -bx | bat -l man -p'"

# regarding kolourpaint:
# s=$(kscreen-doctor -o 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | awk '/Scale:/ {print $2; exit}') QT_SCALE_FACTOR=$(awk "BEGIN { s=$s+0; printf \"%.4f\", (s>0 ? 1/s : 1) }") kolourpaint
