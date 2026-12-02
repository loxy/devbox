# shellcheck shell=bash
# Docker: BuildKit caches, dangling images, the -i image picker, volumes.
# Sourced by bin/vm-cleanup.

scan_docker_caches() {
  local total
  have docker || return 0
  total=$(docker system df --format '{{.Type}} {{.Size}}' 2>/dev/null | sed -n 's/^Build Cache //p')
  # With buildx installed, `docker builder prune` is `docker buildx prune` and
  # acts on the *selected* builder, which may be CROSSBUILDER. The daemon's own
  # builder is named after the active context ("default" unless switched).
  BK_PRUNE=(docker builder prune)
  docker buildx version >/dev/null 2>&1 && BK_PRUNE=(docker buildx prune --builder "$(docker context show)")
  add buildkit safe "BuildKit cache older than ${BUILDKIT_KEEP_DAYS}d (default builder)" "${total:+of $total}"
  if [[ -n $CROSSBUILDER ]] && docker buildx inspect "$CROSSBUILDER" >/dev/null 2>&1; then
    add crossbuild safe "BuildKit cache capped at $CROSSBUILDER_MAX ($CROSSBUILDER)" \
      "$(docker buildx du --builder "$CROSSBUILDER" 2>/dev/null | awk '/^Total:/{print $2}')"
  fi
  # Dangling (untagged) images only. Never `image prune -a`: it deletes every
  # image without a running container, incl. locally-built ones that can't be re-pulled.
  add images safe "dangling Docker images" "$(docker images -qf dangling=true | wc -l) images"
}
run_buildkit() { "${BK_PRUNE[@]}" -f --filter "until=$((BUILDKIT_KEEP_DAYS * 24))h"; }
run_crossbuild() { docker buildx prune --builder "$CROSSBUILDER" -f --max-used-space "$CROSSBUILDER_MAX"; }
run_images() { docker image prune -f; }

# Images no container uses (not even a stopped one), minus KEEP_IMAGES and
# minus what the "images" step (`image prune`) removes anyway, one row per image:
# "label<TAB>refs to delete<TAB>search term<TAB>space freed<TAB>built ago<TAB>note".
# Never deleted automatically: whether an image can be re-pulled or is still
# pinned can't be told from local metadata.
#
# refs = every name of the image. Under the containerd image store a pulled
# image also keeps a repo@sha256 name next to its tag; deleting only the tag
# would free nothing. Images with only such digest names (pulled by digest, or
# left behind when a newer pull took over their tag) are listed as untagged:
# on that store `image prune` never removes them, on overlay2 it does (and
# then they count as dangling and are left out here).
unused_images() {
  local keep_ids=() skip=() ids=() names=() tags=() digests=() id sz age n note
  declare -A size_of=() age_of=()
  (( ${#KEEP_IMAGES[@]} )) && mapfile -t keep_ids < <(docker image inspect -f '{{.Id}}' "${KEEP_IMAGES[@]}" 2>/dev/null)
  mapfile -t skip < <(docker images -q --no-trunc -f dangling=true 2>/dev/null)
  while IFS=$'\t' read -r id sz age; do
    ids+=("$id"); size_of[$id]=$sz; age_of[$id]=$age
  done < <(docker system df -v --format '{{json .Images}}' 2>/dev/null \
    | jq -r --args '.[] | select(.Containers == "0")
        | select(.ID as $id | $ARGS.positional | index($id) | not)
        | [.ID, .UniqueSize, .CreatedSince] | @tsv' "${keep_ids[@]}" "${skip[@]}")
  (( ${#ids[@]} )) || return 0
  docker image inspect -f '{{.Id}}{{range .RepoTags}} {{.}}{{end}}{{range .RepoDigests}} {{.}}{{end}}' \
      "${ids[@]}" 2>/dev/null \
    | while read -r id names_line; do
        [[ -n ${size_of[$id]:-} ]] || continue
        read -ra names <<<"$names_line"
        mapfile -t names < <(printf '%s\n' "${names[@]}" | grep . | sort -u)
        tags=() digests=()
        for n in "${names[@]}"; do [[ $n == *@* ]] && digests+=("$n") || tags+=("$n"); done
        if (( ${#tags[@]} )); then
          note=; (( ${#tags[@]} > 1 )) && note="+$(( ${#tags[@]} - 1 )) more tags"
          printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${tags[0]}" "${names[*]}" "${tags[0]}" \
            "${size_of[$id]}" "${age_of[$id]}" "$note"
        elif (( ${#digests[@]} )); then
          printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${digests[0]%%@*}@${id:7:12}" "${names[*]}" \
            "${digests[0]#*@}" "${size_of[$id]}" "${age_of[$id]}" untagged
        fi
      done
}

# Second checklist for -i, nothing ticked; prints one line per ticked image:
# all its names, space-separated.
pick_images() {
  local rows=() found=() items=() row label refs needle sz age note mark w=20 cols lines choice
  declare -A refs_of=()
  mapfile -t rows < <(unused_images | sort -t $'\t' -k4,4hr)
  (( ${#rows[@]} )) || return 0
  # One grep over the projects marks images they mention (compose files, scripts, docs).
  mapfile -t found < <(printf '%s\n' "${rows[@]}" | cut -f3 \
    | grep -rhoIF --exclude-dir={node_modules,.git,vendor} -f - "$PROJECT_ROOT" 2>/dev/null | sort -u)
  for row in "${rows[@]}"; do
    IFS=$'\t' read -r label refs needle sz age note <<<"$row"
    refs_of[$label]=$refs
    mark=$note
    printf '%s\n' "${found[@]}" | grep -qxF -- "$needle" && mark+="${mark:+, }used in ${PROJECT_ROOT/#"$HOME"/\~}"
    items+=("$label" "$(printf '%9s  built %-14s %s' "$sz" "$age" "$mark")" OFF)
    (( ${#label} > w )) && w=${#label}
  done
  cols=$(tput cols 2>/dev/null || echo 80) lines=$(tput lines 2>/dev/null || echo 24)
  (( w += 56, w > cols )) && w=$cols
  (( lines < 16 )) && lines=16
  choice=$(whiptail --title "vm-cleanup: Docker images" \
             --ok-button "Delete ticked" --cancel-button Skip --checklist \
             "Tick images to delete; each goes with all its names (tags + digests).
Size = space freed, minus layers shared with other images. untagged = older
pull of a tag, or pulled by digest. Locally built ones can't be re-pulled!
Not listed: images a container uses, KEEP_IMAGES." \
             "$lines" "$w" $(( lines - 11 )) "${items[@]}" 3>&1 1>&2 2>&3) || return 0
  for label in $(tr -d '"' <<<"$choice"); do
    [[ -n ${refs_of[$label]:-} ]] && echo "${refs_of[$label]}"
  done
  return 0
}

# Images are picked in -i only, on a second screen (see pick_tagged_images);
# without -i they are only counted in a note.
scan_docker_images() {
  local n
  have docker || return 0
  if have jq; then
    n=$(unused_images | wc -l)
    if (( INTERACTIVE )); then
      (( n )) && add tagged deep "Docker images (pick on next screen)" "$n unused"
    elif (( n )); then
      note "$n Docker images no container uses: vm-cleanup -i lets you pick"
    fi
  fi
  # all=false: only anonymous (64-hex) volumes, on any Docker version; named stay.
  add volumes deep "unused anonymous Docker volumes" \
    "$(docker volume ls -qf dangling=true | grep -cE '^[0-9a-f]{64}$') volumes"
}
# After the main checklist: let the user tick images. Sets TAGGED_COUNT (images)
# and TAGGED_REFS (all their names); returns 1 when nothing was ticked.
pick_tagged_images() {
  local ticked images=()
  # Command substitution, not <(…): whiptail needs the terminal on stdin.
  ticked=$(pick_images)
  mapfile -t images <<<"$ticked"; [[ -n $ticked ]] || images=()
  TAGGED_COUNT=${#images[@]}
  read -ra TAGGED_REFS <<<"${images[*]}"
  (( TAGGED_COUNT ))
}
# One rmi per name: removing one name can take the whole image along
# (overlay2), so a later name being gone already is not a failure.
run_tagged() {
  local r out rc=0
  for r in "${TAGGED_REFS[@]}"; do
    out=$(docker rmi "$r" 2>&1) && echo "$out" && continue
    [[ $out == *'No such image'* ]] || { echo "$out" >&2; rc=1; }
  done
  return $rc
}
run_volumes() { docker volume prune -f --filter all=false; }
