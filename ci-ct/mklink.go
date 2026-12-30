// Temporary test helper: the Iran side of a C-Tunnel tunnel, without the menu. Prints the link.
package main

import (
	"fmt"
	"log"
	"os"

	"ctunnel/pkg/catalog"
	"ctunnel/pkg/tunnel"
)

func main() {
	st, err := catalog.LoadStore("/etc/ctunnel")
	if err != nil {
		log.Fatal(err)
	}
	reverse := os.Getenv("DIRECT") == ""
	tc := catalog.TunnelConfig{Name: "t1", Role: "iran", Method: os.Args[1], LocalIP: os.Args[2], RemoteIP: os.Args[3],
		Reverse: reverse, Index: 1, Token: "0123456789abcdef0123456789abcdef", Ports: []string{"18080=18081"}}
	if _, err := tunnel.ImportForApply(st, &tc); err != nil {
		log.Fatal(err)
	}
	if reverse {
		if err := tunnel.Apply(tc); err != nil {
			log.Fatal(err)
		}
	}
	link, err := catalog.EncodeSetupLink(tc)
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(link)
}
