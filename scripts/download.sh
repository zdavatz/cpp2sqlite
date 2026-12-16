#!/bin/bash
# Alex Bettarini - 22 Jan 2019

# Usage: before running this file do
#   either
#       source steps_public1.source
#   or
#       source steps_public2.source

#STEP_DOWNLOAD_EPHA=true

WD=$(pwd)
SRC_DIR=$(realpath ../)

if [ ! -z "$1" ] ; then
    SRC_DIR=$(realpath $1)
fi

BLD_DIR=$SRC_DIR/build
BIN_DIR=$BLD_DIR

# Issue #3 specifications:
DOWNLOAD_DIR=$SRC_DIR/downloads
OUTPUT_DIR=$SRC_DIR/output

mkdir -p $OUTPUT_DIR
mkdir -p $DOWNLOAD_DIR ; cd $DOWNLOAD_DIR

#echo "SRC_DIR: $SRC_DIR"
#echo "DOWNLOAD_DIR: $DOWNLOAD_DIR"
#echo "OUTPUT_DIR: $OUTPUT_DIR"

#-------------------------------------------------------------------------------
function urlencode() {
# urlencode <string>
    old_lc_collate=$LC_COLLATE
    LC_COLLATE=C
local length="${#1}"
for (( i = 0; i < length; i++ )); do
local c="${1:i:1}"
case $c in
            [a-zA-Z0-9.~_-]) printf "$c" ;;
*) printf '%%%02X' "'$c" ;;
esac
done
    LC_COLLATE=$old_lc_collate
}

# https://gist.github.com/hrwgc/7455343
function validate_url() {
  if [[ `wget -S --spider $1 2>&1 | grep 'HTTP/1.1 200 OK'` ]]; then
    return 0
  else
    return 1
  fi
}

# Swissmedic went live with a new website on 01.12.2026. Every old
# /dam/swissmedic/... URL answers 404; the lists hang off the page below,
# linked as /dam/jcr:<uuid>/<name>_de_fr.<hash>.xlsx, and the hash changes with
# every update - so the URL is read off the page by file name.
SWISSMEDIC_LISTING_URL="https://www.swissmedic.ch/de/therapeutic-products-lists-data/listen-und-verzeichnisse/verzeichnisse-humanarzneimittel.html"

# swissmedic_list_url <name> [<name> ...]  ->  prints the full download URL of
# the first name found, or fails.
#
# A name is the words of a file name in order. Swissmedic renamed the files
# twice within a week: "zugelassene-packungen-ham_de_fr.<hash>.xlsx" on
# 01.12.2026, "Zugelassene_Packungen%20HAM_30112026.<hash>.xlsx" by
# 16.12.2026. So the words may be separated by any of - _ space or %20, case
# ignored, and must start the file name (after the last /) - the same rule as
# aips2sqlite 1.0.6.
function swissmedic_list_url() {
  local page name words href
  page=$(wget -q -O - "$SWISSMEDIC_LISTING_URL") || return 1
  for name in "$@" ; do
    words=$(echo "$name" | sed -E 's/[-_ ]+/([-_ ]|%20)+/g')
    href=$(echo "$page" \
      | grep -oiE "href=\"[^\"]*/${words}[^\"/]*\.xlsx\"" | head -1 | sed -E 's/^href="//; s/"$//')
    [ -n "$href" ] && break
  done
  [ -n "$href" ] || return 1
  case "$href" in
    http*) echo "$href" ;;
    *) echo "https://www.swissmedic.ch$href" ;;
  esac
}

# swissmedic_stand <xlsx>  ->  prints the "Stand / Etat au" date as YYYYMMDD
# (empty when there is none). The same day the new site went live it served
# the lists dated 28.02.2026 after the old site had served 31.10.2026, so a
# download is kept only when it is not older than the file it would replace.
function swissmedic_stand() {
  [ -f "$1" ] || return 0
  unzip -p "$1" xl/sharedStrings.xml 2>/dev/null \
    | grep -oE 'Stand */ *(Etat|État) au:? *[0-9]{1,2}\.[0-9]{1,2}\.[0-9]{4}' | head -1 \
    | grep -oE '[0-9]{1,2}\.[0-9]{1,2}\.[0-9]{4}' \
    | awk -F. '{ printf "%04d%02d%02d\n", $3, $2, $1 }'
}

# swissmedic_older <new> <old>  ->  true when <new> carries an earlier Stand than <old>
function swissmedic_older() {
  local n o
  n=$(swissmedic_stand "$1"); o=$(swissmedic_stand "$2")
  [ -n "$n" ] && [ -n "$o" ] && [ "$n" -lt "$o" ]
}

#-------------------------------------------------------------------------------
# epha no longer needed

if [ $STEP_DOWNLOAD_EPHA ] ; then
wget -N http://download.epha.ch/cleaned/produkte.json -O epha_products_de_json.json
fi

#-------------------------------------------------------------------------------

if [ $STEP_DOWNLOAD_SWISSMEDIC_PACKAGES ] ; then
# Needed in AmiKo
TEMP_FILE=swissmedic_packages_temp.xlsx
# To be extra cautious remove previously downloaded stuff, so there is no way it ends up being reused
rm -f $TEMP_FILE

if FILE1=$(swissmedic_list_url 'zugelassene packungen ham') && wget "$FILE1" -O $TEMP_FILE ; then
    # Issue 126 check integrity of downloaded xlsx (ZIP) file
    unzip -t -qq $TEMP_FILE
    retVal=$?
    if [ $retVal -ne 0 ] ; then
        echo "Error $retVal downloading swissmedic_packages.xlsx"
        if [ ! -f swissmedic_packages.xlsx ] ; then
            echo "First download: abort !"
            exit $retVal
        fi
        echo "Use old file: swissmedic_packages.xlsx"
        rm $TEMP_FILE
    elif swissmedic_older $TEMP_FILE swissmedic_packages.xlsx ; then
        echo "WARNING: $FILE1 is dated $(swissmedic_stand $TEMP_FILE), older than swissmedic_packages.xlsx ($(swissmedic_stand swissmedic_packages.xlsx)) - keeping the old file" 1>&2
        rm $TEMP_FILE
    else
        # Download and validation successful. Give it the intended name, possibly overwriting previous download
        mv -f $TEMP_FILE swissmedic_packages.xlsx
    fi
else
    rm -f $TEMP_FILE
    if [ ! -f swissmedic_packages.xlsx ] ; then
        echo "ERROR: Swissmedic packages list not found on $SWISSMEDIC_LISTING_URL and there is no previous copy" 1>&2
        exit 1
    fi
    echo "WARNING: Swissmedic packages list not found on $SWISSMEDIC_LISTING_URL - keeping swissmedic_packages.xlsx ($(swissmedic_stand swissmedic_packages.xlsx))" 1>&2
fi

fi

if [ $STEP_DOWNLOAD_SWISSMEDIC_HAM ] ; then
# Needed in pharma (src/pha/main.cpp -> SWISSMEDIC2::parseXLXS), not in AmiKo.
# Extended drug list.
#
# Swissmedic renamed the DAM node from erweiterte_ham to erweiterte_ham_ind
# ("mit Indikation", alongside zugelassene_arzneimittel_ham -> ..._ham_ind).
# The old URL had been answering 404 since about Feb 2025 and nobody noticed,
# because `wget -N` leaves the previous file in place and the caller ignored
# its exit code - so pharma.csv was built from a stale list for 18 months.
# Download to a temp name and validate before replacing, like the packages
# list above.
#
# A failure here is a warning, not an abort: this file reaches only pharma,
# and pharma is not part of the gated amiko_data pipeline. Aborting would let
# a Swissmedic outage block the whole AiPS build over an input it never reads.
#
# Since the new Swissmedic website (01.12.2026) the list is
# erweiterte-arzneimittelliste-ham_de_fr.<hash>.xlsx on the listing page,
# by 16.12.2026 Erweiterte_Arzneimittelliste%20HAM_ind_<date>.<hash>.xlsx;
# the "_oind_" file next to it is the list without indication, which "ham ind"
# does not match because the words must be separated.
HAM_FILE="Erweiterte_Arzneimittelliste HAM.xlsx"
HAM_TEMP=erweiterte_ham_temp.xlsx

rm -f $HAM_TEMP
FILE2=$(swissmedic_list_url 'erweiterte arzneimittelliste ham ind' 'erweiterte arzneimittelliste ham de fr') || FILE2="$SWISSMEDIC_LISTING_URL (no link)"
if wget "$FILE2" -O $HAM_TEMP && unzip -t -qq $HAM_TEMP && ! swissmedic_older $HAM_TEMP "$HAM_FILE" ; then
    mv -f $HAM_TEMP "$HAM_FILE"
else
    rm -f $HAM_TEMP
    if [ ! -f "$HAM_FILE" ] ; then
        echo "ERROR: cannot download $FILE2 and there is no previous copy" 1>&2
        exit 1
    fi
    echo "WARNING: cannot download $FILE2, pharma will use the old $HAM_FILE ($(date -r "$HAM_FILE" +%Y-%m-%d))" 1>&2
fi
fi

#-------------------------------------------------------------------------------
# see Java code, file: AllDown.java:254 function: downRefdataPharmaXml
# https://dev.ywesee.com/Refdata/Wget
# http://refdatabase.refdata.ch/Service/Article.asmx?op=Download

if [ $STEP_DOWNLOAD_REFDATA ] ; then

TARGET=refdata_pharma.xml

wget https://files.refdata.ch/simis-public-prod/Articles/1.0/Refdata.Articles.zip -O temp.zip
unzip temp.zip Refdata.Articles.xml

xmllint --format Refdata.Articles.xml > $TARGET

# Clean up xmlns
sed -i -e 's/xmlns.*="[^"]*"//' $TARGET
sed -i -e 's/xsi:.*="[^"]*"//' $TARGET

rm Refdata.Articles.xml
rm temp.zip

# AllHtml.zip carries the Fachinfo/Patinfo content. src/c2s/aips.cpp drops a
# medicine whose html is not on disk (empty contentHTMLPath), so a truncated
# download or an unzip that stops half way silently removes those medicines -
# and all their Swissmedic packages - from the db, without failing the build.
# Therefore: download to a staging name, verify, extract to a staging folder,
# and only then replace the live one. On any failure keep the previous folder
# and exit 1.
ALLHTML_URL=https://files.refdata.ch/simis-public-prod/MedicinalDocuments/AllHtml.zip
ALLHTML_MIN_FILES=${ALLHTML_MIN_FILES:-25000}
ALLHTML_TRIES=${ALLHTML_TRIES:-3}

rm -rf Refdata-AllHtml.new
rm -f Refdata-AllHtml.zip

# Never resume this download. Refdata rewrites the blob around 04:00 CEST, and
# on 2026-08-19 and 2026-08-20 it changed size mid-transfer. wget's own --tries
# picks up where the connection dropped, with a Range request, so it appended
# the tail of the new version to the head of the old one. The result is an
# archive of exactly the announced length, with a valid central directory, that
# is garbage from the splice onwards - 2026-08-20 broke at file #19968, offset
# 704'115'827, the byte where the connection had died. No length or exit-code
# check can see that; only unzip -tqq does. So: one try per attempt, delete the
# partial file, and fetch the whole thing again.
attempt=1
while : ; do
    rm -f Refdata-AllHtml.zip
    if wget --tries=1 --timeout=60 $ALLHTML_URL -O Refdata-AllHtml.zip && \
       unzip -tqq Refdata-AllHtml.zip ; then
        break
    fi
    if [ $attempt -ge $ALLHTML_TRIES ] ; then
        echo "ERROR: no sound $ALLHTML_URL after $ALLHTML_TRIES attempts, keeping the previous Refdata-AllHtml" 1>&2
        rm -f Refdata-AllHtml.zip
        exit 1
    fi
    echo "WARNING: AllHtml.zip attempt $attempt was incomplete or corrupt, starting over" 1>&2
    attempt=$((attempt + 1))
    sleep 30
done

ALLHTML_EXPECTED=$(unzip -l Refdata-AllHtml.zip | tail -1 | awk '{print $2}')
if [ "$ALLHTML_EXPECTED" -lt "$ALLHTML_MIN_FILES" ] ; then
    echo "ERROR: Refdata-AllHtml.zip has only $ALLHTML_EXPECTED files (< $ALLHTML_MIN_FILES), keeping the previous Refdata-AllHtml" 1>&2
    rm -f Refdata-AllHtml.zip
    exit 1
fi

if ! unzip -q Refdata-AllHtml.zip -d Refdata-AllHtml.new ; then
    echo "ERROR: cannot unzip Refdata-AllHtml.zip, keeping the previous Refdata-AllHtml" 1>&2
    rm -rf Refdata-AllHtml.new
    rm -f Refdata-AllHtml.zip
    exit 1
fi

# unzip 6.00 can skip entries and still exit 0, so count what actually landed
ALLHTML_EXTRACTED=$(ls Refdata-AllHtml.new | wc -l)
if [ "$ALLHTML_EXTRACTED" -ne "$ALLHTML_EXPECTED" ] ; then
    echo "ERROR: extracted $ALLHTML_EXTRACTED of $ALLHTML_EXPECTED html files, keeping the previous Refdata-AllHtml" 1>&2
    rm -rf Refdata-AllHtml.new
    rm -f Refdata-AllHtml.zip
    exit 1
fi

rm -rf Refdata-AllHtml
mv Refdata-AllHtml.new Refdata-AllHtml
rm Refdata-AllHtml.zip

fi

#-------------------------------------------------------------------------------

if [ $STEP_DOWNLOAD_BAG ] ; then
wget https://www.xn--spezialittenliste-yqb.ch/File.axd?file=XMLPublications.zip -O XMLPublications.zip
unzip XMLPublications.zip Preparations.xml
mv -f Preparations.xml bag_preparations.xml
rm XMLPublications.zip
fi

if [ $STEP_DOWNLOAD_FHIR ] ; then
    # BAG moved the export on 24.08.2026 and announced it the next evening:
    # /static/fhir/foph-sl-export-* became
    # /static/sl/publication/fhir/foph-sl-publication-*.
    #
    # The old -latest- alias answers 404 while the old dated snapshots stay in
    # place, so this fails by fetching nothing rather than by breaking loudly.
    # There is no language-less default any more; per BAG every url has to name
    # de, fr or it. A preliminary publication now exists in parallel under
    # /static/sl/preliminary/fhir/foph-sl-preliminary-*, which we do not use.
    FHIR_BASE_URL="https://epl.bag.admin.ch/static/sl/publication/fhir"
    FHIR_FILE_PREFIX="foph-sl-publication"
    for LANG in de fr it ; do
        URL="${FHIR_BASE_URL}/${FHIR_FILE_PREFIX}-latest-${LANG}.ndjson"
        echo "Downloading from ${URL}"
        curl -fsSL "${URL}" -o "fhir-sl-${LANG}.ndjson"
    done
fi

#-------------------------------------------------------------------------------

if [ $STEP_DOWNLOAD_SWISSPEDDOSE ] ; then

if [ ! -f $WD/passwords ] ; then
    echo "swisspeddose passwords file not found"
else
source $WD/passwords
URL="https://db.swisspeddose.ch"
POST_DATA="log=${USERNAME}&pwd=${PASSWORD}&a=login&Submit=Log+In"

echo "Logging in"

curl 'https://db.swisspeddose.ch/sign-in/' -X POST \
    --cookie-jar cookiesB.txt \
    -o signed-in.html \
    --data-raw $POST_DATA

echo "Getting dashboard"

curl -H 'User-Agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10.14; rv:65.0) Gecko/20100101 Firefox/65.0' \
    -H "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8" \
    -H "Accept-Language: de,en-US;q=0.7,en;q=0.3" \
    -H "Upgrade-Insecure-Requests: 1" \
    --referer "$URL/sign-in/" \
    --cookie cookiesB.txt \
    "$URL/dashboard/" -o dashboard.html

echo "Got dashboard"

FILENAME_V4=$(grep -o -E 'a href="/app/uploads/xml_publication/swisspeddosepublicationv4-[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}.zip' dashboard.html | awk -F\" '{print $2}')

echo "swisspeddosepublication_v4 filename: $FILENAME_V4"

echo "Getting zip v4"
curl -H "Host: db.swisspeddose.ch" \
    -H "User-Agent: Mozilla/5.0 (X11; Linux x86_64; rv:65.0) Gecko/20100101 Firefox/65.0" \
    -H "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8" \
    -H "Accept-Language: de,en-US;q=0.7,en;q=0.3" \
    -H 'Upgrade-Insecure-Requests: 1' \
    --referer "Referer: $URL/dashboard/" \
    --cookie cookiesB.txt \
    -o 'swisspeddosepublication_v4.zip' \
    "${URL}${FILENAME_V4}"
echo "Got zip"

unzip -o "swisspeddosepublication_v4.zip"

rm "swisspeddosepublication_v4.zip"
mv SwissPedDosePublicationV4.xml "swisspeddosepublication_v4.xml"

rm cookies*.txt
rm dashboard.html
rm signed-in.html
fi
fi

#-------------------------------------------------------------------------------

if [ $STEP_DOWNLOAD_AIPS ] ; then
URL="https://download.swissmedicinfo.ch"
TARGET=AipsDownload.zip

# First get index.html and the first cookie
wget --save-cookies cookieA.txt --keep-session-cookies $URL

VS_VALUE=$(grep -w __VIEWSTATE index.html | awk '{print $5}' | sed 's/value=//g' | sed 's/"//g')
EVVAL_VALUE=$(grep -w __EVENTVALIDATION index.html | awk '{print $5}' | sed 's/value=//g' | sed 's/"//g')

# urlencode VS_VALUE and EVVAL_VALUE, alternatively use curl with --data-urlencode
VS_VALUE=$(urlencode $VS_VALUE)
EVVAL_VALUE=$(urlencode $EVVAL_VALUE)

## First Cookie can be skipped and this code can be deleted if first cookie does not come back.
#VS="__VIEWSTATE=$VS_VALUE"
#EVVAL="__EVENTVALIDATION=$EVVAL_VALUE"
#VSG="__VIEWSTATEGENERATOR=00755B7A"
#BTN_OK="ctl00%24MainContent%24btnOK=Ja%2C+ich+akzeptiere+%2F+Oui%2C+j%E2%80%99accepte+%2F+S%C3%AC%2C+accetto"
#BODY_DATA="${VS}&${VSG}&${EVVAL}&${BTN_OK}"
#
## Then get index2.html and the second cookie
#wget --header 'Host: download.swissmedicinfo.ch' \
#    --user-agent 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_14_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/12.0.3' \
#	--header 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' \
#   	--referer '$URL/Accept.aspx?ReturnUrl=%2f' \
#    --load-cookies=cookieA.txt \
#    --save-cookies cookieB.txt --keep-session-cookies \
#    --header 'Upgrade-Insecure-Requests: 1' \
#    --post-data="$BODY_DATA" \
#	"$URL/Accept.aspx?ReturnUrl=%2f" -O index2.html
#
## Extract data from index2.html hidden fields to be used in POST
#VS_VALUE=$(grep -w __VIEWSTATE index2.html | awk '{print $5}' | sed 's/value=//g' | sed 's/"//g')
#EVVAL_VALUE=$(grep -w __EVENTVALIDATION index2.html | awk '{print $5}' | sed 's/value=//g' | sed 's/"//g')
#
## urlencode VS_VALUE and EVVAL_VALUE, alternatively use curl with --data-urlencode
#VS_VALUE=$(urlencode $VS_VALUE)
#EVVAL_VALUE=$(urlencode $EVVAL_VALUE)

VS="__VIEWSTATE=$VS_VALUE"
EVVAL="__EVENTVALIDATION=$EVVAL_VALUE"
VSG="__VIEWSTATEGENERATOR=CA0B0334"
BTN_YES="ctl00%24MainContent%24BtnYes=Ja"
BODY_DATA="${VS}&${VSG}&${EVVAL}&${BTN_YES}"

wget --header 'Host: download.swissmedicinfo.ch' \
	--user-agent 'Mozilla/5.0 (X11; Linux x86_64; rv:65.0) Gecko/20100101 Firefox/65.0' \
	--header 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8' \
	--header 'Accept-Language: de,en-US;q=0.7,en;q=0.3' \
	--referer '$URL/' \
	--header 'Content-Type: application/x-www-form-urlencoded' \
    --load-cookies=cookieA.txt \
    --load-cookies=cookieB.txt \
	--header 'Upgrade-Insecure-Requests: 1' \
	--method POST \
    --body-data "$BODY_DATA" \
	$URL \
	--output-document $TARGET

file $TARGET | grep "Zip archive data" # Check that we got a zip file with:
RESULT=$?
if [ $RESULT -ne 0 ] ; then
    file --brief $TARGET
    echo -e "$TARGET is not a zip file"
else
    unzip $TARGET -d temp
    mv "$(ls temp/AipsDownload_*.xml)" aips.xml
    rm -r temp
    rm $TARGET
    rm index*
    rm cookie*.txt
fi
fi

if [ $STEP_DOWNLOAD_SAI ] ; then
FILE_PATH=$(curl https://sai.refdata.ch/download | grep -Eo '/download/structuredexportzip/[^"]+' | head -n 1)
URL="https://sai.refdata.ch$FILE_PATH"
TARGET="sai.zip"

wget "$URL" --output-document $TARGET

file $TARGET | grep "Zip archive data" # Check that we got a zip file with:
RESULT=$?
if [ $RESULT -ne 0 ] ; then
    file --brief $TARGET
    echo -e "$TARGET is not a zip file"
else
    ls -lah
    rm -r SAI
    unzip -o $TARGET -d temp
    mv -f temp/SAI SAI
    rm -r temp
fi
fi

if [ $STEP_DOWNLOAD_NONPHARMA ] ; then
    wget http://pillbox.oddb.org/firstbase.xlsx -O nonpharma.xlsx
fi

if [ $STEP_DOWNLOAD_TRANSFER_ZIP ] ; then
  curl -o "transfer.zip" "http://pillbox.oddb.org/TRANSFER.ZIP"
  unzip -o "transfer.zip" -d transfer
  rm transfer.zip
fi
