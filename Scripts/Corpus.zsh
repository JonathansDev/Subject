#!/bin/zsh
# Download the real files of Scripts/Corpus.txt, make sure each is the one the list describes, and
# leave it as UTF-8 in <folder>/<code>.txt, or <code>.content.txt when only its reading is checked.
# It runs in CI only; the files are used there and thrown away.
#
#   Scripts/Corpus.zsh <folder> [--share <i>/<n>]   every n-th file, starting with the i-th
#
# It goes through every file before it ends, and exits with 1 when one could not be had or differs.
# For a file whose line in the list has unknown fields it prints that line with them filled in.

emulate -L zsh
setopt pipe_fail extended_glob

root=${0:A:h:h}
folder=$1 share=1 shares=1
case $2 in
  '') ;;
  --share) [[ $3 == (#b)(<1->)/(<1->) ]] || { print -u2 "--share needs <i>/<n>"; exit 2 }; share=$match[1] shares=$match[2] ;;
  *) print -u2 "unknown option $2"; exit 2 ;;
esac
[[ -n $folder ]] || { print -u2 "usage: Scripts/Corpus.zsh <folder> [--share <i>/<n>]"; exit 2 }
mkdir -p $folder || exit 2
raw=$folder/download
agent="Fugue CI (https://github.com/JonathansDev/$(<$root/Scripts/Phase))"

failures=0 number=0 taken=0
wrong() { print -r -- "$code: $1"; (( failures++ )) }

for entry in ${(f)"$(<$root/Scripts/Corpus.txt)"}; do
  [[ $entry == \#* || -z $entry ]] && continue
  fields=(${=entry})
  (( ${#fields} == 10 )) || { print -u2 -r -- "Corpus.txt: ${fields[1]} has ${#fields} fields, not 10"; exit 2 }
  code=$fields[1] checks=$fields[2] encoding=$fields[3] bytes=$fields[4] sum=$fields[5] address=$fields[9]
  (( number++ % shares == share - 1 )) || continue
  (( taken++ ))
  file=$folder/$code.txt
  [[ $checks == content ]] && file=$folder/$code.content.txt

  if ! curl --fail --silent --show-error --location --retry 3 --retry-all-errors --max-time 300 \
    --user-agent $agent --output $raw $address; then
    wrong "could not be downloaded"
    continue
  fi
  found_bytes=$(wc -c < $raw | tr -d ' ')
  found_sum=${$(shasum -a 256 $raw)[1]}
  if [[ $encoding == UTF-8 ]]; then
    mv $raw $file
  elif ! iconv -f $encoding -t UTF-8 $raw > $file; then
    wrong "could not be made UTF-8 from $encoding"
    rm -f $file
    continue
  fi
  endings=($(perl -0777 -ne '$crlf = () = /\r\n/g; $cr = () = /\r/g; $lf = () = /\n/g; print $lf - $crlf, " ", $crlf, " ", $cr - $crlf' $file))

  if [[ $sum == - || -n ${(M)fields[6,8]:#-} ]]; then
    wrong "the list does not say what it must be; it is"
    print -r -- $code $checks $encoding $found_bytes $found_sum $endings $address $fields[10]
  elif [[ $found_sum != $sum || $found_bytes != $bytes ]]; then
    wrong "is not the file the list describes ($found_bytes bytes, SHA-256 $found_sum)"
  elif [[ "$endings" != "$fields[6,8]" ]]; then
    wrong "has $endings LF, CRLF and CR, not $fields[6,8]"
  fi
done
rm -f $raw
(( failures )) && { print "$failures of $taken files cannot be used."; exit 1 }
print "$taken files are ready."
