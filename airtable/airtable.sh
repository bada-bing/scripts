#!/usr/bin/env bash
#
# airtable - writes records to an Airtable base through the Web API, and lists
# them so a record can be found to update.
#
# It knows nothing about any one base: the base is named by its id (app…) and the
# table by its name or id, so the wardrobe and any later inventory share it.
#
# Usage:
#   airtable.sh add    <base> <table>               < fields     create records
#   airtable.sh update <base> <table> <record-id>   < fields     change a record
#   airtable.sh attach <base> <record-id> <field> <file>         upload a photo
#   airtable.sh list   <base> <table> [<formula>]                records as JSON lines
#   airtable.sh delete <base> <table> <record-id>...             remove records
#
# fields is JSON on stdin, keyed by field name. add takes one object or an array
# of them, one per record:
#
#   airtable.sh add appiI4vETdtpEjda2 Items <<'EOF'
#   {"Name": "Navy overshirt", "Category": "Outerwear", "Colour": ["Navy"], "Grade": 2}
#   EOF
#
# Writes are sent with typecast, so a select option that does not exist yet is
# created rather than refused: a new colour or tag needs no change to the base.
# update replaces only the fields it is given.
#
# attach uploads a local file of at most 5 MB into an attachment field, appended
# to what the field already holds.
#
# list prints one record per line, {"id": …, "fields": {…}}, filtered by an
# Airtable formula when one is given: list appiI4vETdtpEjda2 Items "{Name}='Navy overshirt'".
#
# delete removes records for good, ten to a call.
#
# --dry-run, anywhere after the command, prints the request instead of sending it.
#
# The token is read from $ENV_DIR/airtable/token. The Free plan allows 1,000 API
# calls a month, so add sends records ten to a call, the API's maximum.

set -euo pipefail

API=https://api.airtable.com/v0
CONTENT=https://content.airtable.com/v0
TOKEN_FILE="${ENV_DIR:-$HOME/Developer/toolbox/private/env}/airtable/token"

die() { echo "airtable: $*" >&2; exit 1; }

DRY_RUN=0
args=()
for a in "$@"; do
	if [[ $a == --dry-run ]]; then DRY_RUN=1; else args+=("$a"); fi
done
set -- "${args[@]+"${args[@]}"}"

[[ -r $TOKEN_FILE ]] || die "no token at $TOKEN_FILE"
TOKEN="$(<"$TOKEN_FILE")"

# request <method> <url> [<json body>] - prints the response, fails on an API error
request() {
	local method=$1 url=$2 body=${3:-}
	if ((DRY_RUN)); then
		echo "$method $url"
		[[ -n $body ]] && jq . <<<"$body"
		return 0
	fi
	local response status
	response="$(curl -sS -w '\n%{http_code}' -X "$method" "$url" \
		-H "Authorization: Bearer $TOKEN" \
		-H "Content-Type: application/json" \
		${body:+--data-binary @-} <<<"$body")"
	status="${response##*$'\n'}"
	response="${response%$'\n'*}"
	[[ $status == 2* ]] || die "$method $url: HTTP $status $response"
	printf '%s\n' "$response"
}

urlencode() { jq -rn --arg s "$1" '$s|@uri'; }

cmd_add() {
	(($# == 2)) || die "usage: add <base> <table> < fields"
	local base=$1 table records count i
	table="$(urlencode "$2")"
	records="$(jq -c 'if type == "array" then . else [.] end | map({fields: .})')" || die "stdin is not JSON"
	count="$(jq length <<<"$records")"
	((count > 0)) || die "no records on stdin"
	for ((i = 0; i < count; i += 10)); do
		request POST "$API/$base/$table" \
			"$(jq -c --argjson i "$i" '{records: .[$i:$i+10], typecast: true}' <<<"$records")" |
			if ((DRY_RUN)); then cat; else jq -r '.records[] | "\(.id)\t\(.fields.Name // "")"'; fi
	done
}

cmd_update() {
	(($# == 3)) || die "usage: update <base> <table> <record-id> < fields"
	local base=$1 table=$2 id=$3 fields
	fields="$(jq -c 'if type == "object" then . else error("an object") end')" || die "stdin is not a JSON object"
	request PATCH "$API/$base/$(urlencode "$table")/$id" \
		"$(jq -c '{fields: ., typecast: true}' <<<"$fields")" |
		if ((DRY_RUN)); then cat; else jq -r '"\(.id)\t\(.fields.Name // "")"'; fi
}

cmd_attach() {
	(($# == 4)) || die "usage: attach <base> <record-id> <field> <file>"
	local base=$1 id=$2 field=$3 file=$4 size
	[[ -r $file ]] || die "cannot read $file"
	size="$(stat -f %z "$file")"
	((size <= 5 * 1024 * 1024)) || die "$file is over 5 MB"
	local body
	body="$(jq -cn --arg type "$(file --mime-type -b "$file")" --arg name "$(basename "$file")" \
		--rawfile data <(base64 -i "$file" | tr -d '\n') \
		'{contentType: $type, filename: $name, file: $data}')"
	if ((DRY_RUN)); then
		echo "POST $CONTENT/$base/$id/$(urlencode "$field")/uploadAttachment ($(basename "$file"), $size bytes)"
		return 0
	fi
	request POST "$CONTENT/$base/$id/$(urlencode "$field")/uploadAttachment" "$body" >/dev/null
	echo "$id	$(basename "$file")"
}

cmd_list() {
	(($# == 2 || $# == 3)) || die "usage: list <base> <table> [<formula>]"
	local base=$1 table=$2 formula=${3:-} offset="" url page
	while :; do
		url="$API/$base/$(urlencode "$table")?pageSize=100"
		[[ -n $formula ]] && url+="&filterByFormula=$(urlencode "$formula")"
		[[ -n $offset ]] && url+="&offset=$offset"
		page="$(request GET "$url")"
		((DRY_RUN)) && { echo "$page"; return 0; }
		jq -c '.records[] | {id, fields}' <<<"$page"
		offset="$(jq -r '.offset // empty' <<<"$page")"
		[[ -n $offset ]] || break
	done
}

cmd_delete() {
	(($# >= 3)) || die "usage: delete <base> <table> <record-id>..."
	local base=$1 table ids query i j
	table="$(urlencode "$2")"
	shift 2
	ids=("$@")
	for ((i = 0; i < ${#ids[@]}; i += 10)); do
		query=""
		for ((j = i; j < i + 10 && j < ${#ids[@]}; j++)); do query+="&records%5B%5D=${ids[j]}"; done
		request DELETE "$API/$base/$table?${query#&}" |
			if ((DRY_RUN)); then cat; else jq -r '.records[] | "\(.id)\tdeleted"'; fi
	done
}

(($# > 0)) || die "usage: airtable.sh add|update|attach|list|delete …"
command=$1
shift
case $command in
add) cmd_add "$@" ;;
update) cmd_update "$@" ;;
attach) cmd_attach "$@" ;;
list) cmd_list "$@" ;;
delete) cmd_delete "$@" ;;
*) die "unknown command: $command" ;;
esac
