# Read nm -A -m. Require one external function definition, including
# weak functions in Apple's coalesced text section.
$NF == s && $(NF-1) == "external" && /\(__TEXT,__text(coal_nt)?\)/ {
    member = $0
    sub(/^.*\.a:/, "", member)
    sub(/:[ \t].*$/, "", member)
    count++
}
END {
    if (count != 1 || member !~ /\.o$/) exit 1
    print member
}
