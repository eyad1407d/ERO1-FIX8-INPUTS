#!/bin/sh
# Be Mesh network engine: one LAN (br-mesh, one IP) on both radios, Wi-Fi uplinks via APSTA.
PATH=/usr/sbin:/usr/bin:/sbin:/bin; export PATH
R=/tmp/ero1-wifi; D=/etc/ero1; I=/tmp/ero1-internet; S=$D/saved.tsv; LOG=$R/uplink.log; T=$(printf '\t'); BR=br-mesh; PID=/var/run/ero1-fix12-dnsmasq.pid
IPT=/usr/lib/ero1-netfilter/usr/sbin/iptables
export LD_LIBRARY_PATH=/usr/lib/ero1-netfilter/usr/lib:/lib:/usr/lib XTABLES_LIBDIR=/usr/lib/ero1-netfilter/usr/lib/iptables
mkdir -p $R $D $I; chmod 700 $D; umask 077
# stderr must never reach the JSON reply; data files must exist on a clean device
exec 2>>$LOG
for f in fwd reserve names limits blocked hidden radiooff saved.tsv; do [ -f $D/$f ] || : >$D/$f; done; [ -f $I/upnp ] || : >$I/upnp
wl() { local i; i=$1; shift; /factory/lib/ld-linux.so.3 --library-path /factory/lib /factory/bin/wlctl -i $i "$@"; }
oem() { local b; b=$1; shift; LD_PRELOAD=/factory/lib/libnvram-commit-guard.so /factory/lib/ld-linux.so.3 --library-path /factory/lib /factory/bin/$b "$@"; }
q() { printf '"%s"' "$(printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g;s/"/\\"/g')"; }
emit() { printf '{"ok":%s,"message":%s}\n' $1 "$(q "$2")"; }
logc() { echo "$(date '+%m-%d %H:%M') $*" >>$R/conn.log; }
val() { v=$(cat $D/$1 2>/dev/null); echo "${v:-$2}"; }
band() { [ $1 = wl0 ] && echo 5 || echo 2; }
radio() { case "$1" in 5*) echo wl0 ;; *) echo wl1 ;; esac; }
apif() { if [ ! -f $R/up.$1 ]; then echo $1; elif [ -f $R/apsta.$1 ]; then echo $1.1; fi; }
ifaces() { echo $(apif wl0) $(apif wl1); }
mode() { val mode cable; }
lan_if() { ifaces; [ "$(mode)" = repeater ] && echo eth0; }
one() { [ ! -f $D/nobridge ]; }
lanifs() { if one; then echo $BR; else lan_if; fi; }
neth() { x=$(net3); echo ${x%.*}.$(( (${x##*.}+2)%255 )); }
lanip() { val lanip 192.168.50.1; }
net3() { local x; x=$(lanip); echo ${x%.*}; }
netb() { x=$(net3); echo ${x%.*}.$(( (${x##*.}+1)%255 )); }
# one management address (lanip) from both bands; 5 GHz clients sit in the next subnet
gwip() { if one; then lanip; elif [ $1 = eth0 ]; then echo $(neth).1; elif [ $1 = wl1 ] || [ $1 = wl1.1 ]; then lanip; else val ip.wl0 $(netb).1; fi; }
upl() { [ "$(mode)" != repeater ] && ip route | grep -q '^default.*dev eth0' && echo eth0; for i in wl0 wl1; do [ -f $R/up.$i ] && echo $i; done; }
# the cable becomes the backup whenever a Wi-Fi uplink exists
prefer() {
    [ -f $R/up.wl0 ] || [ -f $R/up.wl1 ] || return 0
    g=$(ip route | awk '/^default.*dev eth0/ && !/metric 100/{print $3;exit}')
    [ -n "$g" ] && { while ip route del default via $g dev eth0 2>/dev/null; do :; done; ip route add default via $g dev eth0 metric 100; }
    for f in /proc/sys/net/ipv4/conf/*/rp_filter; do echo 0 >$f; done
}
step() { logc "$*"; if [ -f $R/op ]; then cat $R/op >$R/step; else echo "$*" >$R/step; fi; }
chg() { echo "$1" >$R/op; echo "$1" >$R/step; later locked reconfig; }
apname() { local n; n=$(sed -n 1p $D/ap.$1 2>/dev/null); [ -n "$n" ] || { [ $1 = wl0 ] && n=BeMesh-XKQF-5G-ERO1 || n=BeMesh-XKQF-2G-ERO1; }; echo "$n"; }
appsk() { sed -n 2p $D/ap.$1 2>/dev/null; }
assoc() { case "$(wl $1 status 2>&1)" in *'Not associated'*) return 1 ;; *BSSID*) return 0 ;; esac; return 1; }
ip4() { echo "$1" | awk -F. 'NF!=4{exit 1}{for(i=1;i<=4;i++)if($i!~/^[0-9]+$/||$i>255)exit 1}'; }
mac_ok() { echo "$1" | grep -qE '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'; }
num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
listed() { grep -qx "$1" $D/$2 2>/dev/null; }
drop_line() { grep -vx "$2" $D/$1 >$D/$1.new 2>/dev/null; mv $D/$1.new $D/$1; }

bridge() {
    local i a f
    if [ "$(mode)" = repeater ]; then
        for f in /proc/[0-9]*; do case "$(tr '\000' ' ' <$f/cmdline 2>/dev/null)" in *udhcpc*eth0*) kill ${f#/proc/} ;; esac; done
        while ip route del default dev eth0 2>/dev/null; do :; done
    fi
    ip addr show dev lo | grep -q "inet $(lanip)/32" && ip addr del $(lanip)/32 dev lo
    if one; then
        brctl addbr $BR; ip link set $BR up
        for i in wl0 wl1; do [ -f $R/up.$i ] && brctl delif $BR $i; done
        for a in $(lan_if); do ip link set $a up; [ -e /sys/class/net/$BR/brif/$a ] || { ip addr flush dev $a; brctl addif $BR $a; }; done
        ip addr show dev $BR | grep -q "inet $(lanip)/" || { ip addr flush dev $BR; ip addr add $(lanip)/24 dev $BR; }
    else
        for a in wl0 wl1 wl0.1 wl1.1 eth0; do brctl delif $BR $a; done; ip link set $BR down; brctl delbr $BR
        ip addr add $(lanip)/32 dev lo
        for a in $(lan_if); do ip link set $a up; ip addr show dev $a | grep -q "inet $(gwip $a)/24" || { ip addr flush dev $a; ip addr add $(gwip $a)/24 dev $a; }; done
    fi
}
site_domains() {
    case "$1" in
      app:youtube) echo 'youtube.com youtu.be youtube-nocookie.com youtubei.googleapis.com youtube.googleapis.com ytimg.com googlevideo.com' ;;
      app:tiktok) echo 'tiktok.com tiktokv.com tiktokcdn.com tiktokd.org musical.ly byteoversea.com bytefcdn-oversea.com ibytedtos.com' ;;
      app:facebook) echo 'facebook.com fb.com fbcdn.net fbsbx.com facebook.net fb.watch messenger.com' ;;
      app:instagram) echo 'instagram.com cdninstagram.com ig.me' ;;
      app:snapchat) echo 'snapchat.com snapchat.net snap.com sc-cdn.net snapkit.com snap-dev.net' ;;
      *) echo "$1" ;;
    esac
}
dns_site_rules() {
    local entry d
    [ -r "$D/sites" ] || return 0
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        for d in $(site_domains "$entry"); do
            case "$d" in ''|*[!a-z0-9.-]*) continue ;; esac
            echo "address=/$d/0.0.0.0"
            echo "address=/$d/::"
        done
    done < "$D/sites"
}
site_rules_refresh() {
    local action entry
    entry=$1; action=$2
    dhcpd
    if /usr/sbin/dnsmasq --test -C "$I/dnsmasq.conf" >>"$LOG" 2>&1; then
        [ "$action" = remove ] && emit true "تم حذف الحجب عن $entry وتحديث إعدادات DNS." || emit true "تم حفظ الحجب عن $entry وتحديث إعدادات DNS."
    else
        emit false 'تم حفظ الاختيار، لكن التحقق من إعداد DNS تعذر. راجع سجل النظام.'
    fi
    return 2
}

portal() { local f; for f in generate_204/index.html gen_204/index.html hotspot-detect.html ncsi.txt/index.html connecttest.txt/index.html redirect/index.html; do case $f in */*) mkdir -p /www/${f%/*} ;; esac; printf '<!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="0;url=http://%s/"><title>Be Mesh</title><a href="http://%s/">Be Mesh</a>' $(lanip) $(lanip) >/www/$f; done; }
dhcpd() {
    local a e m ip x p C hup f
    C=$I/dnsmasq.conf; touch $D/sticky $I/hosts
    # a device keeps the address it got the first time (one per band)
    while read -r e m ip x; do
        mac_ok "$m" && ! awk -v m=$m -v n=${ip%.*} '$1==m && index($2,n".")==1{f=1}END{exit !f}' $D/sticky && echo "$m $ip" >>$D/sticky
    done <$I/dhcp.leases 2>/dev/null
    cat $D/reserve $D/sticky | awk '{k=$1; n=$2; sub(/\.[0-9]+$/,"",n); if(!a[k n]++ && !b[$2]++) print $1","$2}' >$I/hosts.new
    hup=''; cmp -s $I/hosts.new $I/hosts || { mv $I/hosts.new $I/hosts; hup=1; }
    {
        printf 'user=root\nno-hosts\nbind-dynamic\nno-resolv\ndhcp-leasefile=%s/dhcp.leases\ndhcp-hostsfile=%s/hosts\n' $I $I
        for a in $(lanifs); do echo interface=$a; done; echo "address=/bemesh.lan/$(lanip)"; echo "dhcp-script=/usr/lib/ero1-be-mesh/lease.sh"; dns_site_rules; if [ -f $D/captive ] && [ "$(cat $R/inet 2>/dev/null)" = false ]; then echo "address=/#/$(lanip)"; portal; fi
        for x in $(val dns "$(cat $R/dns.wl* $R/dns.eth0 2>/dev/null) $(awk '/^nameserver/{print $2}' /tmp/resolv.conf.d/resolv.conf.auto 2>/dev/null)") 1.1.1.1 8.8.8.8; do ip4 $x && [ $x != 127.0.0.1 ] && echo server=$x; done
        if [ "$(val dhcp on)" = on ]; then
            set -- $(val pool "100 200 12"); echo dhcp-authoritative; echo no-ping
            for a in $(lanifs); do p=$(gwip $a); p=${p%.*}; echo "dhcp-range=$p.$1,$p.$2,255.255.255.0,${3}h"; done
        fi
    } >$C.new
    /usr/sbin/dnsmasq --test -C $C.new >>$LOG 2>&1 || sed -i '/^dhcp-script=/d' $C.new
    p=$(cat $PID 2>/dev/null)
    if cmp -s $C.new $C && [ -n "$p" ] && kill -0 $p 2>/dev/null; then [ -z "$hup" ] || kill -HUP $p; return; fi
    mv $C.new $C
    for f in /proc/[0-9]*; do case "$(tr '\000' ' ' <$f/cmdline 2>/dev/null)" in *dnsmasq*ero1-internet*) kill ${f#/proc/} ;; esac; done
    sleep 1; /usr/sbin/dnsmasq -C $C -x $PID >>$LOG 2>&1 || logc "تعذر تشغيل DHCP"
}
have() { $IPT -t $1 -C $2 $3 2>/dev/null || $IPT -t $1 -A $2 $3; }
# devices behind the Ethernet port (repeater mode only)
wired() {
    [ "$(mode)" = repeater ] || return 0
    if one; then p=$(cat /sys/class/net/eth0/brport/port_no 2>/dev/null); [ -z "$p" ] || brctl showmacs $BR 2>/dev/null | awk -v p=$((p)) '$1==p && $3=="no"{print tolower($2)}'
    else awk '$6=="eth0" && $3!="0x0"{print tolower($4)}' /proc/net/arp; fi
}
devices() { { wired; for a in $(ifaces); do wl $a assoclist 2>/dev/null | awk '{print $2}'; done; awk '{print $2}' $I/dhcp.leases 2>/dev/null; for a in $(lanifs); do awk -v b=$a '$6==b && $3!="0x0"{print $4}' /proc/net/arp; done; } | tr A-F a-f | sort -u; }
ipof() { local x; x=$(awk -v m=$1 'tolower($2)==m{print $3}' $I/dhcp.leases 2>/dev/null | tail -n1); [ -n "$x" ] || x=$(awk -v m=$1 '($6 ~ /^wl/ || $6=="eth0" || $6=="br-mesh") && tolower($4)==m{print $1;exit}' /proc/net/arp); echo $x; }
fw() {
    local a i o m ip x f c L
    for m in nf_conntrack nf_defrag_ipv4 nf_conntrack_ipv4 nf_nat nf_nat_ipv4 nf_nat_masquerade_ipv4 ip_tables iptable_nat iptable_filter ipt_MASQUERADE xt_conntrack xt_state xt_nat; do
        grep -q "^$m " /proc/modules || { f=$(find /usr/lib/ero1-netfilter /lib/modules -name $m.ko | head -n1); [ -n "$f" ] && insmod $f 2>>$LOG; }
    done
    echo 1 >/proc/sys/net/ipv4/ip_forward
    for o in $(upl) $([ "$(mode)" = repeater ] || echo eth0); do have nat POSTROUTING "-o $o -j MASQUERADE"; done
    for x in $(lanifs); do have filter FORWARD "-i $x -j ACCEPT"; have filter FORWARD "-o $x -j ACCEPT"; have filter INPUT "-i $x -j ACCEPT"; done
    prefer
    $IPT -t nat -N BEMPORTAL; $IPT -t nat -F BEMPORTAL; have nat PREROUTING "-j BEMPORTAL"
    [ -f $D/captive ] && [ "$(cat $R/inet 2>/dev/null)" = false ] && for x in $(lanifs); do $IPT -t nat -A BEMPORTAL -i $x -p tcp --dport 80 -j DNAT --to-destination $(lanip):80; done
    $IPT -N BEMWALL; $IPT -F BEMWALL; $IPT -C INPUT -j BEMWALL || $IPT -I INPUT 1 -j BEMWALL
    sleepfw
    [ -f $D/wall ] && for o in $(upl); do $IPT -A BEMWALL -i $o -m state --state NEW -j DROP; done
    $IPT -N BEMACC 2>/dev/null
    for c in FORWARD INPUT OUTPUT; do $IPT -D $c -j BEMACC 2>/dev/null; $IPT -I $c 1 -j BEMACC; done
    for m in $(devices); do ip=$(ipof $m); [ -n "$ip" ] || continue
        have filter BEMACC "-s $ip"; have filter BEMACC "-d $ip"
        listed $m blocked && { $IPT -C BEMACC -s $ip -j DROP 2>/dev/null || $IPT -I BEMACC 1 -s $ip -j DROP; }
    done
    L=$(cat $D/blocked 2>/dev/null)
    for a in $(ifaces); do wl $a mac none; if [ -n "$L" ]; then wl $a mac $L; wl $a macmode 1; else wl $a macmode 0; fi; done
    $IPT -t nat -N BEMFW 2>/dev/null; $IPT -t nat -F BEMFW; have nat PREROUTING "-j BEMFW"
    for o in $(upl); do cat $D/fwd $I/upnp | while read -r pr ex ip in; do $IPT -t nat -A BEMFW -i $o -p $pr --dport $ex -j DNAT --to-destination $ip:$in; done; done
    [ -s $D/dmz ] && for o in $(upl); do $IPT -t nat -A BEMFW -i $o -j DNAT --to-destination $(cat $D/dmz); done
    [ -x /usr/libexec/ero1-shaper ] && /usr/libexec/ero1-shaper apply $D/limits $I/dhcp.leases wl+
}
killauth() { rm -f $R/auth.sig; for p in /proc/[0-9]*; do case "$(tr '\000' ' ' <$p/cmdline 2>/dev/null)" in *'/factory/bin/nas '*|*'/factory/bin/eapd '*) kill ${p#/proc/} ;; esac; done; }
lanset() { local x; x=lan; [ $1 = 0 ] || x=lan$1; oem nvram set "${x}_ifname=$2"; oem nvram set "${x}_ifnames=$3"; }
ifset() { local a kv; a=$1; shift; for kv in "ifname=$a" "$@" akm=psk2 crypto=aes auth=0; do oem nvram set "${a}_$kv"; done; }
apup() { local w; w=0; while [ $w -lt 10 ] && ! assoc $1; do sleep 1; w=$((w+1)); done; [ -f $R/apsta.$1 ] || return 0; wl $1 bss -C 1 down; wl $1 bss -C 1 up; }
authalive() { for p in /proc/[0-9]*; do case "$(tr '\000' ' ' <$p/cmdline 2>/dev/null)" in *'/factory/bin/nas -F '*) return 0 ;; esac; done; return 1; }
secure() {
    local i a n br L X xs xk xw sig
    L=''; for i in wl0 wl1; do a=$(apif $i); [ -n "$a" ] && [ -n "$(appsk $i)" ] && L="$L $a"; done; L=${L# }
    X=''; for i in wl0 wl1; do [ -f $R/ext.$i ] && X="$X $i"; done
    if [ -z "$L$X" ]; then killauth; return 0; fi
    sig="$L|$X|$(one && echo 1)|$(for a in $L; do echo "$(apname ${a%.1})/$(appsk ${a%.1})"; done; for i in $X; do cat $R/ext.$i; done)"
    if [ "$sig" = "$(cat $R/auth.sig 2>/dev/null)" ] && authalive; then
        for a in $L; do listed ${a%.1} radiooff || wl $a bss up; done; return 0
    fi
    killauth; sleep 1
    n=0
    if one && [ -n "$L" ]; then lanset 0 $BR "$L"; n=1; else for a in $L; do lanset $n $a $a; n=$((n+1)); done; fi
    for i in $X; do lanset $n $i $i; n=$((n+1)); done
    while [ $n -lt 5 ]; do lanset $n '' ''; n=$((n+1)); done
    set --
    for a in $L; do
        ifset $a mode=ap "ssid=$(apname ${a%.1})" "wpa_psk=$(appsk ${a%.1})" wsec=4
        wl $a bss down; wl $a sup_wpa 0; wl $a auth 0; wl $a wsec 4; wl $a wpa_auth 128; wl $a wsec_restrict 1; wl $a eap_restrict 1
        br=''; one && br="-l $BR"
        set -- "$@" -i $a $br -A -m 128 -w 4 -s "$(apname ${a%.1})" -g 3600 -k "$(appsk ${a%.1})"
    done
    for i in $X; do
        IFS="$T" read -r xs xk xw <$R/ext.$i; ifset $i mode=sta "ssid=$xs" "wpa_psk=$xk" wsec=$xw
        am=128; [ $xw != 2 ] || am=4; set -- "$@" -i $i -S -m $am -w $xw -s "$xs" -k "$xk"
    done
    oem eapd -nas $L $X >/tmp/eapd.log 2>&1 </dev/null & sleep 2
    oem nas -F "$@" >/tmp/nas.log 2>&1 </dev/null &
    sleep 2
    for a in $L; do wl $a bss up; case $a in *.1) wl ${a%.1} bss -C 1 up ;; esac; done
    echo "$sig" >$R/auth.sig
    # the external supplicant only sees a handshake that starts after it is listening
    for i in $X; do IFS="$T" read -r xs xk xw <$R/ext.$i; wl $i disassoc; am=wpa2psk; [ $xw != 2 ] || am=wpapsk; wl $i join "$xs" imode bss amode $am; [ ! -f $R/apsta.$i ] || apup $i; done
}
# after the local network is rebuilt, prove that data still crosses the uplink
verify() {
    local i t w g
    i=$1; g=$(cat $R/gw.$i)
    for t in 1 2 3; do
        w=0; while [ $w -lt 8 ] && ! assoc $i; do sleep 1; w=$((w+1)); done
        ping -c 2 -W 2 -I $i $g >/dev/null 2>&1 && return 0
        ping -c 2 -W 2 -I $i 1.1.1.1 >/dev/null 2>&1 && return 0
        logc "لا تمر البيانات بعد، إعادة المصافحة ($t)"; wl $i disassoc; sleep 1; wl $i join "$2" imode bss amode wpa2psk; sleep 5
    done
    return 1
}
# manual join with automatic band: look on both radios
findband() { local r; for r in wl1 wl0; do wl $r scan "$1" >/dev/null; done; sleep 4; for r in wl1 wl0; do wl $r scanresults | grep -qxF "SSID: \"$1\"" && { band $r; return; }; done; echo 2; }
apply_ap() {
    local i a
    for i in wl0 wl1; do a=$(apif $i); [ -n "$a" ] || continue
        [ $a = $i ] || { wl $i bss -C 1 down; wl $i ssid -C 1 "$(apname $i)"; }
        wl $a bss down; wl $a ssid "$(apname $i)"; if listed $i hidden; then wl $a closed 1; else wl $a closed 0; fi
        [ -n "$(appsk $i)" ] || { wl $a wsec 0; wl $a wpa_auth 0; wl $a wsec_restrict 0; wl $a eap_restrict 0; }
        if [ -f $D/isolate ]; then wl $a ap_isolate 1; else wl $a ap_isolate 0; fi
        listed $i radiooff || { wl $a bss up; [ $a = $i ] || wl $i bss -C 1 up; }
    done
    secure; bridge; for i in wl0 wl1; do a=$(apif $i); [ -n "$a" ] && listed $i radiooff && wl $a bss down; done
}
# stop access-point helpers, plus the station supplicant of one radio
killnas() { for p in /proc/[0-9]*; do case "$(tr '\000' ' ' <$p/cmdline 2>/dev/null)" in *'/factory/bin/nas -F -i '$1' -S '*|*'/factory/bin/nas '*' -A '*|*'/factory/bin/eapd '*) kill ${p#/proc/} ;; esac; done; }
to_ap() {
    local c
    rm -f $R/ext.$1 $R/up.$1 $R/gw.$1 $R/dns.$1 $R/bad.$1 $R/apsta.$1; ip route del default dev $1 2>/dev/null
    killauth; sleep 1
    wl $1.1 bss down; ip addr flush dev $1.1
    wl $1 bss down; wl $1 disassoc; wl $1 down; wl $1 apsta 0; wl $1 mbss 0; wl $1 sup_wpa 0 >>$LOG; wl $1 wsec 0; wl $1 wpa_auth 0; wl $1 ap 1; wl $1 infra 1
    c=$(val chan.$1); [ -n "$c" ] && wl $1 chanspec $c; wl $1 up; ip addr flush dev $1
}
# the local network and its DHCP server are rebuilt after every change of radio role
# report NAT truthfully for the boot script: only "ready" if the rule and forwarding really exist
natstate() {
    if $IPT -t nat -S POSTROUTING 2>/dev/null | grep -q MASQUERADE && [ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ]; then
        echo ready
    elif [ "$(mode)" = repeater ] && [ ! -f "$R/up.wl0" ] && [ ! -f "$R/up.wl1" ]; then
        # No upstream has been selected yet: NAT cannot be active until the repeater
        # obtains a WAN route. This is an expected pending state, not a boot failure.
        echo pending
    else
        echo unavailable
    fi >"$I/nat.status"
}
relan() { apply_ap; rm -f $I/dnsmasq.conf; dhcpd; fw; natstate; }
reconfig() {
    any=''
    for i in wl0 wl1; do [ -f $R/apsta.$i ] || continue; any=1; n=$(cat $R/up.$i)
        join "$n" "$(N="$n" B=$(band $i) awk -F "$T" '$1==ENVIRON["N"]&&$3==ENVIRON["B"]{print $2;exit}' $S)" $(band $i) >$R/uplink.result
    done
    [ -n "$any" ] || relan
    rm -f $R/op $R/step
}
radio_sta() {
    local x
    wl $1 bss down; wl $1 down
    if [ $2 = apsta ]; then wl $1 mbss 1; wl $1 apsta 1; wl $1 ap 1; wl $1 infra 1; wl $1 ssid -C 1 "$(apname $1)"
    else wl $1 apsta 0; wl $1 mbss 0; wl $1 ap 0; wl $1 infra 1; fi
    wl $1 up; ip link set $1 up
}
# the sequence proven on this router: encryption set on the station before joining
# try the driver supplicant first, then the factory external one; success means a DHCP lease
# DHCP on one uplink; 2 = the external network clashes with our own addresses
lease() {
    local i g mt
    i=$1; rm -f $R/gateway $R/dns; ip link set $i promisc on
    interface=$i udhcpc -i $i $([ $i = wl0 ] && echo -B) -n -q -t 6 -T 2 -s /usr/sbin/ero1-wifi-dhcp-script >>$LOG
    g=$(cat $R/gateway 2>/dev/null)
    case "$g" in
      '') WHY='تم الربط لكن الشبكة لم ترسل عنوان IP (غالباً كلمة المرور خطأ)'; return 1 ;;
      $(net3).*|$(netb).*|$(neth).*) WHY="الشبكة الخارجية تستخدم $g وهو نفس نطاق الراوتر؛ غيّر عنوان الراوتر من قسم الشبكة"; return 2 ;;
    esac
    echo $g >$R/gw.$i; cp $R/dns $R/dns.$i; mt=5; [ $i = wl1 ] && mt=6; ip route replace default via $g dev $i metric $mt
}
standby() { ip route del default dev $1; ip addr flush dev $1; rm -f $R/dns.$1 $R/bad.$1; }
other() { if [ $1 = wl0 ]; then echo wl1; else echo wl0; fi; }
activate() {
    local i o
    i=$1; o=$(other $i); [ -f $R/up.$i ] || return 1
    [ -f $R/up.$o ] && standby $o
    echo $i >$R/active; lease $i && { dhcpd; fw; logc "الإنترنت الآن عبر $(cat $R/up.$i) ($(band $i)G)"; }
}
failover() { local i; for i in wl0 wl1; do [ -f $R/up.$i ] && { activate $i; return; }; done; rm -f $R/active; }
link() {
    local i m methods N g mt
    : >$R/report.txt; i=$1; WHY='الشبكة خارج المدى أو رفضت الربط'
    methods='drv4 nas4 nas2'
    # the 5 GHz radio has no in-driver supplicant
    case "$(wl $i sup_wpa 2>&1)" in *nsupported*) methods='nas4 nas6 nas2' ;; esac
    [ -n "$3" ] || methods=open
    for m in $methods; do
        rm -f $R/ext.$i; wl $i disassoc
        case $m in
          open) wl $i wsec 0; wl $i wpa_auth 0; wl $i join "$2" imode bss amode open ;;
          drv*) wl $i wsec ${m#drv}; wl $i wpa_auth 128; wl $i sup_wpa 1; wl $i set_pmk "$3"; wl $i join "$2" imode bss amode wpa2psk ;;
          nas*) wl $i wsec ${m#nas}; if [ $m = nas2 ]; then wl $i wpa_auth 4; else wl $i wpa_auth 128; fi; printf '%s\t%s\t%s\n' "$2" "$3" ${m#nas} >$R/ext.$i; secure ;;
        esac >>$LOG
        N=0; while [ $N -lt 12 ] && ! assoc $i; do sleep 1; N=$((N+1)); done
        if assoc $i; then
            sleep 4; step "تم الربط بـ $2، جاري طلب عنوان IP ($m)…"
            lease $i && return 0
            [ $? = 2 ] && return 1
        fi
        logc "المحاولة $m: $WHY"
        rm -f $R/ext.$i
    done
    return 1
}
join() {
    local n k i b o md ok prev
    n=$1; k=$2; case "$3" in a*) set -- "$1" "$2" $(findband "$1") ;; esac; i=$(radio "$3"); b=$(band $i)
    [ -n "$k" ] || k=$(N="$n" B=$b awk -F "$T" '$1==ENVIRON["N"]&&$3==ENVIRON["B"]{print $2;exit}' $S 2>/dev/null)
    [ -z "$k" ] || { [ ${#k} -ge 8 ] && [ ${#k} -le 63 ]; } || { emit false 'كلمة المرور من 8 إلى 63 حرفاً.'; return 1; }
    o=wl0; [ $i = wl0 ] && o=wl1
    [ -f $R/up.$i ] && to_ap $i
    prev=''
    [ -f $R/up.$o ] && { prev=$(cat $R/up.$o); to_ap $o; relan; logc "$prev تبقى محفوظة كاحتياط"; }
    step "جاري الاتصال بـ $n (${b}G)…"
    ok=''; WHY='لا يمكن إيقاف بث النطاقين معاً؛ افصل الشبكة الأخرى أولاً'
    for md in apsta plain; do
        [ $md = apsta ] && [ -f $D/noapsta ] && continue
        [ $md = plain ] && [ ! -f $D/noapsta ] && continue
        killauth; sleep 1; brctl delif $BR $i; ip addr flush dev $i; radio_sta $i $md
        if [ $md = apsta ] && [ ! -d /sys/class/net/$i.1 ]; then logc "التعريف لم ينشئ $i.1"; WHY="تعذر إنشاء الشبكة المحلية بجانب الاتصال، فأبقيت شبكتك كما هي"; continue; fi
        echo "$n" >$R/up.$i
        if link $i "$n" "$k"; then ok=$md; break; fi
        rm -f $R/up.$i; break
    done
    if [ -n "$ok" ]; then
        [ $ok = apsta ] && { : >$R/apsta.$i; wl $i bss -C 1 up; ip link set $i.1 up; }
        [ $ok = plain ] && logc "تنبيه: بث ${b}G المحلي متوقف أثناء هذا الاتصال"
        relan
        { printf '%s\t%s\t%s\n' "$n" "$k" $b; N="$n" B=$b awk -F "$T" '!($1==ENVIRON["N"]&&$3==ENVIRON["B"])' $S 2>/dev/null; } | awk -F "$T" '!seen[$1 FS $3]++' >$S.new; mv $S.new $S
        echo $i >$R/active; rm -f $R/off.*; if verify $i "$n"; then rm -f $R/bad.$i; apup $i; logc "البيانات تمر عبر ${b}G"; else : >$R/bad.$i; logc "تنبيه: تم الربط بـ $n لكن البيانات لا تمر"; fi; step "تم الاتصال بـ $n"; rm -f $R/step; emit true "تم الاتصال بـ $n"
    else
        to_ap $i; relan; step "فشل الاتصال بـ $n: $WHY"; rm -f $R/step; emit false "تعذر الاتصال: $WHY"; [ -z "$prev" ] || join "$prev" '' $(band $o) >/dev/null; return 1
    fi
}
# saved networks in range, strongest signal first: "rssi<TAB>name<TAB>key<TAB>band"
ranked() {
    local r
    for r in wl0 wl1; do wl $r scan >/dev/null; done; sleep 5
    for r in wl0 wl1; do wl $r scanresults | awk -v b=$(band $r) '/^SSID: /{n=substr($0,8,length($0)-8)} /RSSI:/{for(j=1;j<NF;j++)if($j=="RSSI:"&&n!="")print $(j+1)"\t"b"\t"n; n=""}'; done >$R/near
    awk -F "$T" -v ex="$1" 'NR==FNR{k=$2 FS $3; if(!(k in r)||$1+0>r[k])r[k]=$1+0; next} (($3 FS $1) in r) && $1!=ex {print r[$3 FS $1] FS $0}' $R/near $S | sort -t "$T" -k1,1 -rn
}
join_best() {
    local g n k b
    ranked "$1" >$R/ranked
    while IFS="$T" read -r g n k b <&3; do
        logc "أقوى شبكة محفوظة قريبة: $n ($g dBm)"; join "$n" "$k" $b >$R/uplink.result && return 0
    done 3<$R/ranked
    return 1
}
auto() {
    [ "$(mode)" != cable ] && [ ! -f $R/up.wl0 ] && [ ! -f $R/up.wl1 ] && [ ! -f $R/off.wl0 ] && [ ! -f $R/off.wl1 ] && [ -s $S ] && join_best ''
}
# a saved network other than the failed one that is in range
backup() { join_best "$1"; }
check() {
    local i n k
    for i in wl0 wl1; do
        [ -f $R/up.$i ] || continue
        n=$(cat $R/up.$i)
        if assoc $i; then
            if ping -c 2 -W 2 -I $i $(cat $R/gw.$i) >/dev/null 2>&1 || ping -c 2 -W 2 -I $i 1.1.1.1 >/dev/null 2>&1; then
                rm -f $R/bad.$i $R/fails; ip route replace default via $(cat $R/gw.$i) dev $i metric 5
            else
                : >$R/bad.$i; echo x >>$R/fails
                [ $(grep -c x $R/fails) -lt 3 ] || { rm -f $R/fails; backup "$n"; }
            fi
        else
            logc "انقطع الاتصال بـ $n"
            k=$(N="$n" awk -F "$T" '$1==ENVIRON["N"]{print $2;exit}' $S)
            if link $i "$n" "$k"; then logc "عاد الاتصال بـ $n"; apup $i; else to_ap $i; relan; backup "$n"; fi
        fi
    done
}
# the Ethernet port as Internet source: (re)start DHCP whenever a cable appears
cable() {
    local p c; p=/var/run/ero1-cable.pid
    if [ "$(mode)" = repeater ]; then rm -f $R/cable $R/dns.eth0; return 0; fi
    [ -e /sys/class/net/br-mesh/brif/eth0 ] && brctl delif $BR eth0
    if [ -f $D/wan ]; then [ ! -s $p ] || { kill $(cat $p) 2>/dev/null; rm -f $p $R/cable; }; return 0; fi
    ip link set eth0 up
    if [ "$(cat /sys/class/net/eth0/carrier 2>/dev/null)" != 1 ]; then rm -f $R/cable; return 0; fi
    c=$(cat /sys/class/net/eth0/carrier_changes 2>/dev/null)
    [ "$c" = "$(cat $R/cc 2>/dev/null)" ] || { rm -f $R/cable; logc "الكابل: تغيرت الوصلة، تحديث العنوان"; }
    if [ -f $R/cable ] && [ ! -f $R/up.wl0 ] && [ ! -f $R/up.wl1 ]; then
        if ping -c 1 -W 2 -I eth0 1.1.1.1 >/dev/null 2>&1; then rm -f $R/cfail
        else echo x >>$R/cfail; [ $(grep -c x $R/cfail) -lt 4 ] || { rm -f $R/cable $R/cfail; }; fi
    fi
    [ -f $R/cable ] && kill -0 $(cat $p 2>/dev/null) 2>/dev/null && return 0
    echo "$c" >$R/cc
    ifdown lan >/dev/null 2>&1; ip link set eth0 up
    [ -s $p ] && kill $(cat $p) 2>/dev/null
    udhcpc -i eth0 -f -p $p -t 5 -A 5 -s /usr/lib/ero1-be-mesh/cable-dhcp.sh </dev/null >>$LOG 2>&1 &
    : >$R/cable
}
cable_watch() {
    local carrier previous changes
    [ "$(mode)" = repeater ] && { rm -f $R/carrier.state; return 0; }
    carrier=$(cat /sys/class/net/eth0/carrier 2>/dev/null)
    case "$carrier" in 0|1) ;; *) return 0 ;; esac
    previous=$(cat $R/carrier.state 2>/dev/null)
    if [ -z "$previous" ]; then
        echo "$carrier" >$R/carrier.state
        [ "$carrier" = 1 ] && cable
        return 0
    fi
    if [ "$carrier" = "$previous" ]; then
        if [ "$carrier" = 1 ] && [ ! -f "$D/wan" ]; then
            local p pid
            p=/var/run/ero1-cable.pid; pid=$(cat "$p" 2>/dev/null)
            if [ ! -f "$R/cable" ] || [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then cable; fi
        fi
        return 0
    fi
    echo "$carrier" >$R/carrier.state
    changes=$(cat /sys/class/net/eth0/carrier_changes 2>/dev/null)
    [ -z "$changes" ] || echo "$changes" >$R/cc
    if [ "$carrier" = 1 ]; then
        logc "تم توصيل الكابل"
        rm -f $R/cable
        cable
    else
        logc "تم فصل الكابل"
        rm -f $R/cable $R/dns.eth0 $R/cable.lease
    fi
}
internet_watch() {
    local current previous server answer
    current=false
    server=$(lanip)
    if ping -c 1 -W 1 1.1.1.1 >/dev/null 2>&1; then
        if command -v nslookup >/dev/null 2>&1; then
            answer=$(nslookup -timeout=2 -retry=1 openwrt.org "$server" 2>/dev/null)
            if printf '%s\n' "$answer" | awk '
                /^Name:[[:space:]]/ { seen=1; next }
                seen && /^Address([[:space:]][0-9]+)?:[[:space:]]*/ {
                    addr=$0; sub(/^Address([[:space:]][0-9]+)?:[[:space:]]*/, "", addr)
                    split(addr, fields, /[[:space:]]/); addr=fields[1]
                    if ((addr ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ || addr ~ /^[0-9A-Fa-f:]+$/) && addr != "0.0.0.0" && addr != "::") ok=1
                }
                END { exit !ok }
            '; then current=true; fi
        fi
    fi
    previous=$(cat $R/inet 2>/dev/null)
    if [ "$current" != "$previous" ]; then
        echo "$current" >$R/inet
        if [ "$current" = true ]; then logc "الإنترنت يعمل: الاتصال وDNS متاحان"; else logc "الإنترنت غير مكتمل: تعذر الوصول أو حل أسماء النطاقات"; fi
    fi
}
heal() {
    cable
    local a i
    bridge
    for a in $(ifaces); do listed ${a%.1} radiooff || [ "$(wl $a bss | tail -n1)" = up ] || wl $a bss up; done
    dhcpd; fw; upnp
}
upnp() {
    run=''
    for f in /proc/[0-9]*; do case "$(tr '\000' ' ' <$f/cmdline 2>/dev/null)" in '/usr/sbin/ero1-upnpd '*) if [ -f $D/upnp ] && [ "$(tr '\000' ' ' <$f/cmdline)" = "/usr/sbin/ero1-upnpd $(lanip) " ]; then run=1; else kill ${f#/proc/}; fi ;; esac; done
    [ -f $D/upnp ] || { : >$I/upnp; return 0; }
    [ -n "$run" ] || /usr/sbin/ero1-upnpd $(lanip) </dev/null >/dev/null 2>&1 &
}
sysinfo() {
    printf '"dev":{"name":%s,"build":%s,"os":%s,"kernel":%s,"arch":%s,"cores":%s,"mem":%s,"eth":%s,"mac5":%s,"mac2":%s},"wan":[' "$(q "$(cat /proc/sys/kernel/hostname)")" "$(q "$(head -n1 /etc/ero1-build-id)")" "$(q "$(sed -n "s/^DISTRIB_DESCRIPTION='\(.*\)'/\1/p" /etc/openwrt_release)")" "$(q "$(uname -r)")" "$(q "$(uname -m)")" $(grep -c ^processor /proc/cpuinfo) $(awk '/^MemTotal/{print int($2/1024)}' /proc/meminfo) "$(q "$(cat /sys/class/net/eth0/address)")" "$(q "$(cat /sys/class/net/wl0/address)")" "$(q "$(cat /sys/class/net/wl1/address)")"
    c=''; for i in wl0 wl1; do [ -f $R/up.$i ] || continue; st=$(wl $i status)
        printf '%s{"b":"%s","ssid":%s,"ip":%s,"gw":%s,"bssid":%s,"rssi":%s,"chan":%s}' "$c" $(band $i) "$(q "$(cat $R/up.$i)")" "$(q "$(ip -4 addr show $i | awk '/inet /{print $2;exit}')")" "$(q "$(cat $R/gw.$i)")" "$(q "$(echo "$st" | sed -n 's/.*BSSID: \([0-9A-Fa-f:]*\).*/\1/p')")" "$(q "$(wl $i rssi | head -n1)")" "$(q "$(wl $i chanspec | head -n1)")"; c=,; done
    printf '],"air":['; c=''; for i in wl0 wl1; do a=$(apif $i); [ -n "$a" ] || continue
        printf '%s{"b":"%s","ssid":%s,"mac":%s,"chan":%s,"n":%s,"sec":"%s","on":%s}' "$c" $(band $i) "$(q "$(apname $i)")" "$(q "$(wl $a cur_etheraddr | awk '{print $2}')")" "$(q "$(wl $a chanspec | head -n1)")" $(wl $a assoclist | grep -c assoclist) "$([ -n "$(appsk $i)" ] && echo WPA2 || echo مفتوحة)" $(listed $i radiooff && echo false || echo true); c=,; done
    printf '],"upnp":%s,"isolate":%s,"maps":[' $([ -f $D/upnp ] && echo true || echo false) $([ -f $D/isolate ] && echo true || echo false); lines <$I/upnp; printf '],'
}
# wait for the background loop to finish instead of silently dropping the request
ntp() { ntpd -n -q -p pool.ntp.org -p time.google.com -p 162.159.200.1 >>$LOG & p=$!; ( sleep 20; kill $p ) >/dev/null & w=$!; wait $p; r=$?; kill $w; [ $r = 0 ] && : >$R/synced; return $r; }
paused() { awk -v m=$1 -v t=$(cut -d. -f1 /proc/uptime) '$1==m && $2>t{f=1}END{exit !f}' $D/paused 2>/dev/null; }
sleepfw() {
    local a b off days d now h x
    $IPT -N BEMSLEEP; $IPT -F BEMSLEEP; $IPT -D FORWARD -j BEMSLEEP; $IPT -I FORWARD 1 -j BEMSLEEP
    for x in $(awk '{print $1}' $D/paused 2>/dev/null); do paused $x && { h=$(ipof $x); [ -z "$h" ] || $IPT -A BEMSLEEP -s $h -j DROP; }; done
    [ -f $D/sleep ] && [ -f $R/synced ] || return 0
    days=''; read -r a b off days <$D/sleep
    h=${a%:*}; x=${a#*:}; a=$((${h#0}*60+${x#0})); h=${b%:*}; x=${b#*:}; b=$((${h#0}*60+${x#0}))
    d=$(( $(date +%s)/60 + off )); now=$(( d % 1440 )); d=$(( (d/1440 + 4) % 7 ))
    # Days: 0=Sunday. A window that crosses midnight belongs to the day it started.
    [ $a -gt $b ] && [ $now -lt $b ] && d=$(( (d + 6) % 7 ))
    case ",${days:-0,1,2,3,4,5,6}," in *,$d,*) : ;; *) return 0 ;; esac
    if [ $a -le $b ]; then [ $now -ge $a ] && [ $now -lt $b ] || return 0; else [ $now -ge $a ] || [ $now -lt $b ] || return 0; fi
    for x in $(lanifs); do $IPT -A BEMSLEEP -i $x -j DROP; done
}
usage() { local rx tx i v; rx=0; tx=0; for i in $(upl); do v=$(cat /sys/class/net/$i/statistics/rx_bytes); rx=$((rx+${v:-0})); v=$(cat /sys/class/net/$i/statistics/tx_bytes); tx=$((tx+${v:-0})); done; echo "$rx $tx"; }
afterleave() { relan; }
out() { printf '{"ok":true,"message":%s,"lines":[' "$(q "$1")"; lines; printf ']}\n'; }
sys() {
    local x f
    case "$1" in
      ifaces) { ip -o addr; echo; cat /proc/net/dev; } 2>&1 | out '' ;;
      routes) { cat $D/routes 2>/dev/null | sed 's/^/ثابت: /'; ip route; } 2>&1 | out '' ;;
      route) set -- $2; case "$1" in */*) ;; *) emit false 'اكتب الشبكة هكذا 10.0.0.0/24'; return ;; esac
        ip route add "$1" via "$2" 2>>$LOG && { echo "$1 $2" >>$D/routes; emit true 'أضيف المسار.'; } || emit false 'تعذرت إضافة المسار.' ;;
      unroute) set -- $2; ip route del "$1" 2>>$LOG; sed -i "\#^$1 #d" $D/routes; emit true 'حُذف المسار.' ;;
      firewall) { echo '== filter'; $IPT -nvL; echo '== nat'; $IPT -t nat -nvL; } 2>&1 | out '' ;;
      log) logread 2>&1 | tail -n 120 | out '' ;;
      kernel) dmesg | tail -n 120 | out '' ;;
      ps) ps w 2>&1 | head -n 90 | out '' ;;
      kill) num "$2" && [ $2 -gt 100 ] && kill $2 && emit true 'أُنهيت العملية.' || emit false 'رقم عملية غير مقبول.' ;;
      mounts) { df -h; echo; mount; } 2>&1 | out '' ;;
      startup) for f in /etc/init.d/*; do x=${f##*/}; if ls /etc/rc.d/S??$x >/dev/null 2>&1; then echo "$x|on"; else echo "$x|off"; fi; done | out '' ;;
      service) set -- $2; case "$1" in ''|*/*|ero1-*|network|boot|done|umount) emit false 'هذه الخدمة يديرها النظام ولا تغير من هنا.'; return ;; esac
        case "$2" in enable|disable|restart|stop|start) /etc/init.d/$1 $2 >>$LOG 2>&1; emit true "تم: $2 $1" ;; *) emit false 'إجراء غير معروف.' ;; esac ;;
      cron) cat /etc/crontabs/root 2>/dev/null | out '' ;;
      cronset)
        mkdir -p /etc/crontabs || { emit false 'تعذر تجهيز المهام المجدولة.'; return 2; }
        CT=/etc/crontabs/root; TMP=/etc/crontabs/root.ero1-new
        [ -f "$CT" ] || : >"$CT"
        case "$2" in
          clear)
            grep -v 'ERO1-DAILY-REBOOT' "$CT" >"$TMP" 2>/dev/null || :
            ;;
          reboot\|*)
            # reboot|HH:MM[|browser_offset_minutes|days]
            IFS='|' read -r TASK CLOCK OFF DAYS <<EOT
$2
EOT
            [ "$TASK" = reboot ] || { emit false 'المهمة غير مدعومة.'; return 2; }
            case "$CLOCK" in [01][0-9]:[0-5][0-9]|2[0-3]:[0-5][0-9]) : ;; *) emit false 'اختر وقتاً صحيحاً بصيغة 24 ساعة.'; return 2 ;; esac
            Z=$(date +%z); ZH=${Z#?}; ZH=${ZH%??}; ZM=${Z#???}; ROFF=$(( ${ZH#0}*60 + ${ZM#0} )); case "$Z" in -*) ROFF=$(( -ROFF )) ;; esac
            [ -n "$OFF" ] || OFF=$ROFF
            [ -n "$DAYS" ] || DAYS=0,1,2,3,4,5,6
            echo "$OFF" | grep -qE '^-?[0-9]{1,4}$' && echo "$DAYS" | grep -qE '^[0-6](,[0-6])*$' || { emit false 'أيام أو توقيت غير صالح.'; return 2; }
            H=${CLOCK%:*}; M=${CLOCK#*:}; T=$(( ${H#0}*60 + ${M#0} + ROFF - OFF )); SHIFT=0
            [ $T -ge 0 ] || { T=$(( T + 1440 )); SHIFT=6; }
            [ $T -lt 1440 ] || { T=$(( T - 1440 )); SHIFT=1; }
            CDAYS=''; for x in $(echo "$DAYS" | tr ',' ' '); do CDAYS="$CDAYS${CDAYS:+,}$(( (x + SHIFT) % 7 ))"; done
            grep -v 'ERO1-DAILY-REBOOT' "$CT" >"$TMP" 2>/dev/null || :
            printf '%s %s * * %s /sbin/reboot # ERO1-DAILY-REBOOT %s %s\n' "$(( T % 60 ))" "$(( T / 60 ))" "$CDAYS" "$CLOCK" "$DAYS" >>"$TMP" || { rm -f "$TMP"; emit false 'تعذر كتابة المهمة.'; return 2; }
            ;;
          *) emit false 'اختر مهمة reboot وحدد وقت التنفيذ.'; return 2 ;;
        esac
        chmod 600 "$TMP" && mv "$TMP" "$CT" || { rm -f "$TMP"; emit false 'تعذر حفظ جدول المهام.'; return 2; }
        /etc/init.d/cron restart >>$LOG 2>&1 || { emit false 'حُفظ الجدول لكن تعذر إعادة تشغيل خدمة cron.'; return 2; }
        if [ "$2" = clear ]; then emit true 'أُزيل موعد Be Mesh لإعادة التشغيل، وبقيت المهام الأخرى كما هي.'; else emit true "تمت جدولة إعادة التشغيل عند $CLOCK."; fi
        ;;
      keys) cut -c1-60 /etc/dropbear/authorized_keys 2>/dev/null | out '' ;;
      key) case "$2" in 'ssh-rsa '*|'ssh-ed25519 '*) mkdir -p /etc/dropbear; echo "$2" >>/etc/dropbear/authorized_keys; emit true 'أضيف المفتاح.' ;; *) emit false 'مفتاح غير صالح.' ;; esac ;;
      backup) for f in $D/*; do [ -f $f ] && sed "s|^|${f##*/}: |" $f; done | out 'نسخة نصية من إعدادات Be Mesh (تحتوي كلمات المرور)' ;;
      upload0|upload) [ $1 = upload ] || : >/tmp/ero1-upload.apk
        [ $(wc -c </tmp/ero1-upload.apk) -lt 4194304 ] || { emit false 'الملف أكبر من 4 ميجابايت.'; return; }
        CHUNK="$2" ucode -e 'print(b64dec(getenv("CHUNK")))' >>/tmp/ero1-upload.apk && emit true 'جزء مستلم.' || emit false 'تعذر استلام الملف.' ;;
      pkg) set -- $2; /usr/libexec/ero1-package-admin "$1" "$2" ;;
      *) emit false 'قسم غير معروف.' ;;
    esac
}
locked() { w=0; until mkdir $R/lock 2>/dev/null; do sleep 2; w=$((w+1)); [ $w -lt 90 ] || return 1; done; "$@"; rmdir $R/lock; }
bg() { ( locked "$@" >$R/uplink.result; rm -f $R/step ) </dev/null >/dev/null 2>&1 & }
wan() {
    case "$1" in
      dhcp) rm -f $D/wan $R/cable $R/dns.eth0; ip addr flush dev eth0; later locked cable ;;
      static) set -- $2
        ip4 "$1" && num "$2" && ip4 "$3" && ip4 "$4" || return 1
        echo "$1 $2 $3 $4 $5" >$D/wan; echo "$4 $5" >$R/dns.eth0; ip addr flush dev eth0; ip addr add $1/$2 dev eth0; ip route replace default via $3 dev eth0; for x in $4 $5; do echo "nameserver $x"; done >/tmp/resolv.conf.d/resolv.conf.auto; later locked cable ;;
      *) return 1 ;;
    esac
}
diag() {
    y() { if "$@" >/dev/null 2>&1; then echo سليم; else echo فشل; fi; }
    echo "الوصول إلى 1.1.1.1: $(y ping -c 2 -W 2 1.1.1.1)"
    echo "تحليل الأسماء: $(y nslookup openwrt.org $(lanip))"
    echo "تمرير IP: $(cat /proc/sys/net/ipv4/ip_forward)"
    for o in $(upl); do echo "NAT على $o: $(y $IPT -t nat -C POSTROUTING -o $o -j MASQUERADE)"; done
    echo "منافذ الشبكة المحلية: $(ifaces)"
    echo "مسرّع CTF: $(grep -c '^ctf ' /proc/modules)"
    ip route; $IPT -t nat -nvL POSTROUTING; $IPT -nvL FORWARD
}
clients() {
    c=''; acc=$($IPT -nvx -L BEMACC 2>/dev/null); on=''; W=$(echo $(wired))
    for a in $(ifaces); do for m in $(wl $a assoclist 2>/dev/null | awk '{print tolower($2)}'); do on="$on $m=$a"; done; done
    for m in $(devices); do mac_ok $m || continue
        a=''; for p in $on; do [ "${p%=*}" = $m ] && a=${p#*=}; done
        b=''; sig=''; secs=''
        [ -n "$a" ] && { case "$a" in wl0*) b=5G ;; *) b=2.4G ;; esac; sig=$(wl $a rssi $m 2>/dev/null | head -n1); secs=$(wl $a sta_info $m 2>/dev/null | awk '/in network/{print $3}'); }
        ip=$(ipof $m); host=$(awk -v m=$m 'tolower($2)==m && $4!="*"{print $4}' $I/dhcp.leases 2>/dev/null | tail -n1)
        seen=$(grep "^$m|" $I/seen 2>/dev/null); [ -n "$host" ] || host=$(echo "$seen" | cut -d'|' -f2); [ "$host" != '*' ] || host=''
        cab=false; case " $W " in *" $m "*) cab=true; [ -n "$a" ] || b='كابل' ;; esac
        up=0; down=0
        [ -n "$ip" ] && { up=$(echo "$acc" | awk -v ip=$ip '$(NF-1)==ip && $NF=="0.0.0.0/0" && !/DROP/{print $2;exit}'); down=$(echo "$acc" | awk -v ip=$ip '$NF==ip && $(NF-1)=="0.0.0.0/0"{print $2;exit}'); }
        printf '%s{"kind":%s,"wired":%s,"paused":%s,"mac":"%s","ip":%s,"host":%s,"name":%s,"band":"%s","online":%s,"signal":%s,"secs":%s,"up":%s,"down":%s,"blocked":%s,"frozen":%s,"limit":%s}' "$c" "$(q "$(echo "$seen" | cut -d'|' -f3)")" $cab $(paused $m && echo true || echo false) $m "$(q "$ip")" "$(q "$host")" "$(q "$(awk -F "$T" -v m=$m '$1==m{print $2}' $D/names 2>/dev/null)")" "$b" $([ -n "$a" ] && echo true || echo false) "$(q "$sig")" "$(q "$secs")" ${up:-0} ${down:-0} $(listed $m blocked && echo true || echo false) $(grep -q "^$m " $D/reserve 2>/dev/null && echo true || echo false) "$(q "$(awk -v m=$m '$1==m{print $2}' $D/limits 2>/dev/null)")"
        c=,
    done
}
lines() { c=''; while IFS= read -r x; do printf '%s%s' "$c" "$(q "$x")"; c=,; done; }
info() {
    printf '{"ok":true,"clients":['; clients
    printf '],'; sysinfo
    printf '"time":%s,"synced":%s,' $(date +%s) $([ -f $R/synced ] && echo true || echo false); printf '"cable":%s,' $([ "$(cat /sys/class/net/eth0/carrier 2>/dev/null)" = 1 ] && echo true || echo false); set -- $(usage); printf '"captive":%s,"ip5":"%s","inet":%s,"rx":%s,"tx":%s,"sleep":%s,' $([ -f $D/captive ] && echo true || echo false) $(val ip.wl0 $(netb).1) $(cat $R/inet 2>/dev/null || echo null) ${1:-0} ${2:-0} "$(q "$(val sleep '')")"; wan_cfg=$(val wan ''); if [ -n "$wan_cfg" ]; then set -- $wan_cfg; wan_ip=${1:-}; wan_mask=${2:-}; wan_gw=${3:-}; wan_dns1=${4:-}; wan_dns2=${5:-}; else wan_cidr=$(ip -o -4 addr show dev eth0 2>/dev/null | awk 'NR==1{print $4}'); wan_ip=${wan_cidr%/*}; wan_mask=${wan_cidr#*/}; [ "$wan_mask" != "$wan_cidr" ] || wan_mask=''; wan_gw=$(ip -4 route show default dev eth0 2>/dev/null | awk 'NR==1{for(i=1;i<=NF;i++)if($i=="via"){print $(i+1);exit}}'); set -- $(cat $R/dns.eth0 2>/dev/null); wan_dns1=${1:-}; wan_dns2=${2:-}; fi
    printf '"chans":{"wl0":"%s","wl1":"%s"},"wanc":%s,"wanlive":{"ip":%s,"mask":%s,"gw":%s,"dns1":%s,"dns2":%s},"sites":[' "$(echo $(wl wl0 channels) | tr -cd '0-9 ')" "$(echo $(wl wl1 channels) | tr -cd '0-9 ')" "$(q "$wan_cfg")" "$(q "$wan_ip")" "$(q "$wan_mask")" "$(q "$wan_gw")" "$(q "$wan_dns1")" "$(q "$wan_dns2")"; cat $D/sites 2>/dev/null | lines; printf '],'; printf '"rf":{"wl0":{"w":"%s","p":"%s"},"wl1":{"w":"%s","p":"%s"}},' "$(val width.wl0 '')" "$(val power.wl0 '')" "$(val width.wl1 '')" "$(val power.wl1 '')"; printf '"saved":['; c=''; [ -r $S ] && while IFS="$T" read -r n k b; do [ -n "$n" ] || continue; printf '%s{"n":%s,"b":"%s"}' "$c" "$(q "$n")" $b; c=,; done <<EOF
$(awk -F "$T" '!seen[$1 FS $3]++' $S)
EOF
    printf '],"links":['; c=''; for i in wl0 wl1; do [ -f $R/up.$i ] && [ -f $R/gw.$i ] && { printf '%s{"b":"%s","n":%s,"ok":%s,"active":%s}' "$c" $(band $i) "$(q "$(cat $R/up.$i)")" $([ -f $R/bad.$i ] && echo false || echo true) $([ "$(cat $R/active)" = $i ] && echo true || echo false); c=,; }; done
    printf '],"ap":{'; c=''; for i in wl0 wl1; do printf '%s"%s":{"name":%s,"key":%s,"hidden":%s,"off":%s,"chan":%s}' "$c" $i "$(q "$(apname $i)")" "$(q "$(appsk $i)")" $(listed $i hidden && echo true || echo false) $(listed $i radiooff && echo true || echo false) "$(q "$(val chan.$i)")"; c=,; done
    set -- $(val pool "100 200 12")
    printf '},"merged":%s,"setup":%s,"lan":{"ip":"%s","dhcp":"%s","s":"%s","e":"%s","h":"%s"},' "$([ -f $D/merged ] && q "$(cat $D/merged)" || echo null)" $([ -f $D/setup ] && echo true || echo false) $(lanip) $(val dhcp on) $1 $2 $3
    printf '"dns":%s,"dmz":%s,"fwd":[' "$(q "$(val dns '')")" "$(q "$(val dmz '')")"; lines <$D/fwd
    printf '],"sys":{"up":%s,"mem":%s,"load":"%s","eth":%s,"gw":%s},' $(cut -d. -f1 /proc/uptime) $(awk '/^MemAvailable|^MemFree/{m=$2}END{print int(m/1024)}' /proc/meminfo) "$(cut -d' ' -f1 /proc/loadavg)" "$(q "$(ip -4 addr show eth0 | awk '/inet /{print $2;exit}')")" "$(q "$(ip route | awk '/^default/{print $3" ("$5")";exit}')")"
    printf '"mode":"%s","wall":%s,"single":%s,"apsta":%s,"step":%s,"busy":%s,"log":[' $(mode) $([ -f $D/wall ] && echo true || echo false) $(one && echo true || echo false) $([ -f $D/noapsta ] && echo false || echo true) "$(q "$(cat $R/step 2>/dev/null)")" $([ -f $R/step ] && echo true || echo false); grep -vF 'BOOT_AP_RECONFIG_SKIPPED' $R/conn.log 2>/dev/null | tail -n 40 | lines
    printf ']}\n'
}
set_ap() { printf '%s\n%s\n' "$2" "$3" >$D/ap.$1; }
okname() { [ -n "$1" ] && [ ${#1} -le 32 ]; }
okpsk() { [ -z "$1" ] || { [ ${#1} -ge 8 ] && [ ${#1} -le 63 ]; }; }
setup() {
    local n5 n2 k5 k2
    IFS=$(printf '\037') read -r n5 n2 k5 k2 <<EOF
$1
EOF
    okname "$n5" && okname "$n2" && okpsk "$k5" && okpsk "$k2" || return 1
    set_ap wl0 "$n5" "$k5"; set_ap wl1 "$n2" "$k2"; rm -f $D/merged; [ "$n5" = "$n2" ] && echo "$n5" >$D/merged; : >$D/setup
    jb=''; IFS="$T" read -r jb jn jk <<EOF
$2
EOF
    ( sleep 2; locked apply_ap; [ -n "$jb" ] && locked join "$jn" "$jk" $jb >$R/uplink.result ) </dev/null >/dev/null 2>&1 &
}
later() { ( sleep 2; "$@" ) </dev/null >/dev/null 2>&1 & }
net() {
    case "$1" in
      quickstatus) emit true "$([ "$(cat /sys/class/net/eth0/carrier 2>/dev/null)" = 1 ] && echo true || echo false)|$(cat "$R/inet" 2>/dev/null || echo null)"; return 2 ;;
      scan)
        local tmp sorted scanned skipped failed scan_message i b r sec n mac ch width first
        tmp=/tmp/ero1-scan.$$; sorted=$tmp.sorted
        : >"$tmp" || { emit false 'تعذر تجهيز نتائج البحث.'; return 2; }
        scanned=0; skipped=0; failed=0
        # Scan only idle local AP radios, one at a time. Never touch active uplinks/APSTA.
        for i in wl0 wl1; do
            b=$(band "$i")
            if [ -f "$R/up.$i" ] || [ -f "$R/apsta.$i" ]; then
                skipped=$((skipped+1)); logc "تم تجاوز مسح ${b}G حفاظاً على الوصلة الخارجية"; continue
            fi
            if ! wl "$i" scan >/dev/null 2>>"$LOG"; then
                failed=$((failed+1)); logc "تعذر بدء مسح ${b}G"; continue
            fi
            sleep 4
            wl "$i" scanresults 2>>"$LOG" | awk -v b="$b" -f /usr/lib/ero1-be-mesh/wifi-scan.awk >>"$tmp"
            scanned=$((scanned+1))
        done
        sort -rn "$tmp" >"$sorted" 2>/dev/null || cp "$tmp" "$sorted"
        if [ "$scanned" -eq 0 ] && [ "$skipped" -gt 0 ]; then
            scan_message='تم تجاوز النطاقات المستخدمة كوصلة خارجية حفاظاً على الاتصال.'
        elif [ "$scanned" -eq 0 ] && [ "$failed" -gt 0 ]; then
            scan_message='تعذر بدء البحث على النطاقات المتاحة؛ راجع سجل الاتصال.'
        elif [ "$skipped" -gt 0 ]; then
            scan_message='اكتمل البحث في النطاق المتاح، وتم تجاوز النطاق المتصل للحفاظ على الإنترنت.'
        else
            scan_message='اكتمل البحث في النطاقين.'
        fi
        printf '{"ok":true,"message":%s,"list":[' "$(q "$scan_message")"
        first=1
        while IFS="$T" read -r r b sec n mac ch width; do
            [ -n "$n" ] || continue
            [ "$first" -eq 1 ] || printf ','
            printf '{"b":"%s","n":%s,"r":%s,"sec":%s,"mac":%s,"ch":%s,"width":%s}' "$b" "$(q "$n")" "${r:-0}" "$(q "$sec")" "$(q "$mac")" "$(q "$ch")" "$(q "$width")"
            first=0
        done <"$sorted"
        printf ']}\n'
        rm -f "$tmp" "$sorted"
        return 2 ;;
      name) mac_ok "$2" || return 1; { awk -F "$T" -v m="$2" '$1!=m' $D/names 2>/dev/null; printf '%s\t%s\n' "$2" "$3"; } >$D/names.new; mv $D/names.new $D/names ;;
      site) case "$2" in ''|.*|*[!a-z0-9.-]*) return 1 ;; *.*) ;; *) return 1 ;; esac
        mkdir -p "$D"; touch "$D/sites" || return 1
        grep -qxF "$2" "$D/sites" 2>/dev/null || printf '%s\n' "$2" >>"$D/sites" || return 1
        site_rules_refresh "$2" add; return $? ;;
      appsite) case "$2" in youtube|tiktok|facebook|instagram|snapchat) ;; *) return 1 ;; esac
        entry="app:$2"; mkdir -p "$D"; touch "$D/sites" || return 1
        grep -qxF "$entry" "$D/sites" 2>/dev/null || printf '%s\n' "$entry" >>"$D/sites" || return 1
        site_rules_refresh "$entry" add; return $? ;;
      unsite) [ -f "$D/sites" ] || : >"$D/sites"
        grep -vxF "$2" "$D/sites" >"$D/sites.new" 2>/dev/null || :
        mv "$D/sites.new" "$D/sites" || return 1
        site_rules_refresh "$2" remove; return $? ;;
      block) mac_ok "$2" || return 1; listed $2 blocked || echo $2 >>$D/blocked; fw; for a in $(ifaces); do wl $a deauthenticate $2; done ;;
      unblock) mac_ok "$2" || return 1; drop_line blocked $2; ip=$(ipof $2); [ -n "$ip" ] && $IPT -D BEMACC -s $ip -j DROP; fw ;;
      freeze|unfreeze) mac_ok "$2" || return 1; awk -v m=$2 '$1!=m' $D/reserve >$D/reserve.new 2>/dev/null; [ $1 = freeze ] && { ip=$(ipof $2); [ -n "$ip" ] || return 1; echo "$2 $ip" >>$D/reserve.new; }; mv $D/reserve.new $D/reserve; dhcpd ;;
      limit) mac_ok "$2" || return 1; [ -z "$3" ] || num "$3" || return 1; awk -v m=$2 '$1!=m' $D/limits >$D/limits.new 2>/dev/null; [ -n "$3" ] && echo "$2 $3" >>$D/limits.new; mv $D/limits.new $D/limits
        if [ -x /usr/libexec/ero1-shaper ]; then fw; else emit true 'حُفظت القيمة. لن تُطبق السرعة حتى تُضاف أداة ero1-shaper.'; return 2; fi ;;
      lan) set -- $2; ip4 "$1" && num "$2" && num "$3" && num "$4" && [ $2 -ge 2 ] && [ $3 -le 254 ] && [ $2 -lt $3 ] || return 1
        case "$1" in 192.168.*|10.*) ;; *) return 1 ;; esac
        echo $1 >$D/lanip; echo "$2 $3 $4" >$D/pool; $IPT -t nat -F POSTROUTING; later heal ;;
      dhcp) case "$2" in on|off) echo $2 >$D/dhcp; dhcpd ;; *) return 1 ;; esac ;;
      dns) for x in $2; do ip4 $x || return 1; done; [ -n "$2" ] && echo "$2" >$D/dns || rm -f $D/dns; dhcpd ;;
      wan) wan "$2" "$3" || return 1 ;;
      fwd) set -- $2; case "$1" in tcp|udp) ;; *) return 1 ;; esac; num "$2" && ip4 "$3" && num "$4" || return 1; echo "$1 $2 $3 $4" >>$D/fwd; fw ;;
      unfwd) drop_line fwd "$2"; fw ;;
      dmz) [ -z "$2" ] && rm -f $D/dmz || { ip4 "$2" || return 1; echo $2 >$D/dmz; }; fw ;;
      hide|radio) case "$2" in wl0|wl1) w=$2 ;; both) w="wl0 wl1" ;; *) return 1 ;; esac; f=hidden; [ $1 = radio ] && f=radiooff; on=1; listed ${w%% *} $f && on=''; for x in $w; do drop_line $f $x; [ -z "$on" ] || echo $x >>$D/$f; done; chg 'جاري تغيير إعدادات الشبكة' ;;
      chan) case "$2" in wl0|wl1) ;; *) return 1 ;; esac; [ -f $R/up.$2 ] && return 1; case "$3" in *[!0-9/a-z]*) return 1 ;; esac
        if [ -n "$3" ]; then echo $3 >$D/chan.$2; else rm -f $D/chan.$2; fi; wl $2 down; [ -n "$3" ] && wl $2 chanspec $3; wl $2 up; later locked relan ;;
      merge) if [ "$2" = on ]; then cp $D/ap.wl0 $D/bak.wl0; cp $D/ap.wl1 $D/bak.wl1; echo BeMesh-XKQF >$D/merged; set_ap wl0 BeMesh-XKQF 8r6gxkqf; set_ap wl1 BeMesh-XKQF 8r6gxkqf
        else rm -f $D/merged $D/ap.wl0 $D/ap.wl1; cp $D/bak.wl0 $D/ap.wl0; cp $D/bak.wl1 $D/ap.wl1; fi; if [ "$2" = on ]; then chg 'جاري دمج الشبكتين'; else chg 'جاري إلغاء دمج الشبكتين'; fi ;;
      merged) okname "$2" && okpsk "$3" || return 1; echo "$2" >$D/merged; set_ap wl0 "$2" "$3"; set_ap wl1 "$2" "$3"; chg 'جاري دمج الشبكتين في اسم واحد' ;;
      setup) setup "$2" "$3" ;;
      skip) : >$D/setup ;;
      mode) case "$2" in auto|repeater|cable) ;; *) return 1 ;; esac; echo $2 >$D/mode; rm -f $I/dnsmasq.conf $R/off.wl*; $IPT -t nat -F POSTROUTING
        if [ $2 = cable ]; then for i in wl0 wl1; do [ -f $R/up.$i ] && { : >$R/off.$i; to_ap $i; }; done; fi
        rm -f $R/cable; if [ $2 != repeater ]; then ip addr flush dev eth0; later locked cable; fi
        later locked relan ;;
      wall) if [ "$2" = on ]; then : >$D/wall; else rm -f $D/wall; fi; fw ;;
      report) emit true "$( { tail -n 40 $R/report.txt; for a in $(ifaces); do echo "== AP $a wsec=$(wl $a wsec) wpa=$(wl $a wpa_auth)"; done; tail -n 8 /tmp/nas.log; tail -n 4 /tmp/eapd.log; } 2>&1 | tr '\n' '|')"; return 2 ;;
      single) if [ "$2" = on ]; then rm -f $D/nobridge; else : >$D/nobridge; fi; rm -f $I/dnsmasq.conf; $IPT -F FORWARD; chg 'جاري تطبيق التغيير' ;;
      speed) t0=$(cut -d' ' -f1 /proc/uptime); b=$(wget -q -T 15 -O - http://speedtest.tele2.net/5MB.zip | wc -c); [ "$b" -gt 100000 ] || { emit false 'تعذر قياس السرعة.'; return 2; }
        emit true "سرعة التنزيل التقريبية: $(awk -v b=$b -v a=$t0 -v z=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.1f Mbps",b*8/1000000/((z-a)>0?z-a:1)}')"; return 2 ;;
      sleep) if [ "$2" = off ]; then rm -f $D/sleep; else echo "$2" | grep -qE '^[0-2][0-9]:[0-5][0-9] [0-2][0-9]:[0-5][0-9] -?[0-9]+( [0-6](,[0-6])*)?$' || return 1; echo "$2" >$D/sleep; fi; sleepfw ;;
      best) wl wl1 scan; sleep 5; emit true "$(wl wl1 scanresults | awk '{for(i=1;i<NF;i++)if($i=="Channel:"){c=$(i+1)+0; n[c<=3?1:c<=8?6:11]++}} END{b=1; if(n[6]+0<n[b]+0)b=6; if(n[11]+0<n[b]+0)b=11; printf "أفضل قناة لـ 2G هي %d (الشبكات المجاورة: ق1=%d ق6=%d ق11=%d)",b,n[1],n[6],n[11]}')"; return 2 ;;
      use) case "$2" in wl0|wl1) ;; *) return 1 ;; esac; [ -f $R/up.$2 ] || return 1; later locked activate $2; emit true 'جاري التحويل…'; return 2 ;;
      relan) locked relan ;;
      renew) rm -f $R/cable; later locked cable ;;
      pause|resume) mac_ok "$2" || return 1; awk -v m=$2 '$1!=m' $D/paused >$D/paused.new 2>/dev/null; if [ $1 = pause ]; then num "${3:-60}" && [ ${3:-60} -gt 0 ] || return 1; echo "$2 $(($(cut -d. -f1 /proc/uptime)+${3:-60}*60))"; else :; fi >>$D/paused.new; mv $D/paused.new $D/paused; fw ;;
      site) case "$2" in ''|.*|*[!a-z0-9.-]*) return 1 ;; *.*) ;; *) return 1 ;; esac; grep -qx "$2" $D/sites 2>/dev/null || echo "$2" >>$D/sites; dhcpd ;;
      unsite) drop_line sites "$2"; dhcpd ;;
      width) case "$2" in wl0|wl1) ;; *) return 1 ;; esac
        [ ! -f $R/up.$2 ] || { emit false 'لا يمكن تغيير العرض أثناء اتصال هذا النطاق بشبكة خارجية.'; return 2; }
        p=$(wl $2 chanspec | sed 's/[^0-9].*//'); num "$p" || return 1
        case "$3" in 20) m=1; c=$p ;; 40) m=3; if [ $2 = wl0 ]; then c=$p/40; elif [ $p -le 7 ]; then c=${p}l; else c=${p}u; fi ;; 80) [ $2 = wl0 ] || return 1; m=7; c=$p/80 ;; *) return 1 ;; esac
        b=2g; [ $2 = wl0 ] && b=5g
        wl $2 down; wl $2 bw_cap $b 0x$m; wl $2 chanspec $c; wl $2 up; echo $c >$D/chan.$2; echo $3 >$D/width.$2; later locked relan ;;
      power) case "$2" in wl0|wl1) ;; *) return 1 ;; esac
        if [ "$3" = auto ]; then wl $2 txpwr1 -1; rm -f $D/power.$2; else num "$3" && [ $3 -ge 5 ] && [ $3 -le 30 ] || return 1; wl $2 txpwr1 -o -d $3; echo $3 >$D/power.$2; fi ;;
      captive) if [ "$2" = on ]; then : >$D/captive; else rm -f $D/captive; fi; dhcpd; fw ;;
      addr) case "$2" in wl0|wl1) ;; *) return 1 ;; esac
        if [ "$3" = on ]; then rm -f $D/nobridge; else ip4 "$3" || return 1; case "$3" in 192.168.*.1) ;; *) return 1 ;; esac; : >$D/nobridge
          if [ $2 = wl0 ]; then [ "$3" != "$(lanip)" ] || return 1; echo "$3" >$D/ip.wl0; else echo "$3" >$D/lanip; fi; fi
        rm -f $I/dnsmasq.conf; $IPT -F FORWARD; $IPT -t nat -F POSTROUTING; chg 'جاري تغيير عنوان الشبكة' ;;
      sys) sys "$2" "$3"; return 2 ;;
      ntp) ntp && return 0; emit false 'تعذرت المزامنة، تأكد من اتصال الإنترنت.'; return 2 ;;
      settime) num "$2" && date -s "@$2" >/dev/null && : >$R/synced ;;
      apsta) for i in wl0 wl1; do [ -f $R/up.$i ] && { to_ap $i; : >$R/off.$i; }; done; if [ "$2" = on ]; then rm -f $D/noapsta; else : >$D/noapsta; fi; later locked relan ;;
      upnpfw) fw ;;
      upnp) if [ "$2" = on ]; then : >$D/upnp; else rm -f $D/upnp; fi; upnp; fw ;;
      isolate) if [ "$2" = on ]; then : >$D/isolate; else rm -f $D/isolate; fi; later locked relan ;;
      hostname) case "$2" in ''|*[!A-Za-z0-9-]*) emit false 'استخدم حروفاً إنجليزية وأرقاماً وشرطة فقط.'; return 2 ;; esac; [ ${#2} -le 32 ] || return 1; echo "$2" >$D/hostname; echo "$2" >/proc/sys/kernel/hostname ;;
      diag) emit true "$(diag 2>&1 | tr '\n' '|')"; return 2 ;;
      fix) $IPT -t nat -F POSTROUTING; $IPT -F FORWARD; rm -f $I/dnsmasq.conf; heal ;;
      ping) case "$2" in ''|-*|*[!A-Za-z0-9.-]*) return 1 ;; esac; emit true "$(ping -c 4 -W 2 "$2" 2>&1 | tail -n 3 | tr '\n' ' ')"; return 2 ;;
      wifi) later locked relan ;;
      retry) rm -f $R/off.wl*; bg auto ;;
      clearlog) : >$R/conn.log ;;
      reboot) later reboot ;;
      reset) rm -rf $D; mkdir -p $D; : >$R/conn.log; later locked relan ;;
      *) return 1 ;;
    esac
}
case "$1" in
 info|status) info ;;
 net) shift; net "$@" >$R/net.out 2>>$LOG; c=$?; if [ $c = 2 ]; then cat $R/net.out; elif [ $c = 0 ]; then emit true 'تم التطبيق.'; else emit false 'تعذر التنفيذ، تحقق من القيم.'; fi ;;
 join) [ -f $R/step ] && { emit false 'عملية اتصال جارية، انتظر.'; exit; }; echo 'جاري التحضير للاتصال…' >$R/step; bg join "$2" "$3" "$4"; emit true 'جاري الاتصال…' ;;
 leave) for i in ${2:-wl0 wl1}; do [ -f $R/up.$i ] && { : >$R/off.wl0; : >$R/off.wl1; to_ap $i >>$LOG; logc "تم الفصل ($(band $i)G)"; }; done; later locked afterleave; emit true 'تم الفصل.' ;;
 forget) N="$2" awk -F "$T" '$1!=ENVIRON["N"]' $S >$S.new && mv $S.new $S; emit true 'حُذفت الشبكة.' ;;
 ssid) okname "$3" || { emit false 'اسم غير صالح.'; exit; }; set_ap $2 "$3" "$(appsk $2)"; chg 'جاري تغيير اسم الشبكة'; emit true 'حُفظ الاسم.' ;;
 password) okpsk "$3" || { emit false 'كلمة المرور من 8 إلى 63 حرفاً.'; exit; }; set_ap $2 "$(apname $2)" "$3"; chg 'جاري تغيير كلمة المرور'; emit true 'حُفظت كلمة المرور.' ;;
 boot)
    rmdir $R/lock 2>/dev/null; rm -f $R/step; sleep 5; w=0
    while [ $w -lt 60 ] && kill -0 $(cat /var/run/ero1-wifi-boot.pid 2>/dev/null) 2>/dev/null; do sleep 2; w=$((w+1)); done
    [ -s $D/hostname ] && cat $D/hostname >/proc/sys/kernel/hostname
    set -- $(cat $D/wan 2>/dev/null); [ -n "$1" ] && wan static "$*"
    locked apply_ap >>$LOG 2>&1; locked heal >>$LOG 2>&1
    ( while :; do sleep 1; locked cable_watch >>$LOG 2>&1; done ) &
    ( while sleep 6; do locked cable >>$LOG 2>&1; done ) &
    ( while :; do sleep 2; internet_watch >>$LOG 2>&1; done ) &
    n=0; while :; do
        [ $((n%10)) = 0 ] && locked auto >>$LOG 2>&1
        [ -f $R/synced ] || ntp >>$LOG 2>&1
        sleep 25; locked check >>$LOG 2>&1; locked heal >>$LOG 2>&1; n=$((n+1))
    done ;;
esac
