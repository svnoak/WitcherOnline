package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"html"
	"math"
	"net/http"
	"os"
)

// statusHandler serves the player count as an SVG badge and as JSON.
func statusHandler(r *relay, fontPath string) http.Handler {
	font := ""
	if data, err := os.ReadFile(fontPath); err == nil {
		font = base64.StdEncoding.EncodeToString(data)
	}

	svg := func(w http.ResponseWriter, _ *http.Request) {
		players, _, _ := r.snapshot()
		writeUncached(w, "image/svg+xml; charset=utf-8", []byte(statusSVG(len(players), font)))
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/status.svg", svg)
	mux.HandleFunc("/players.svg", svg)
	mux.HandleFunc("/status.json", func(w http.ResponseWriter, _ *http.Request) {
		players, _, _ := r.snapshot()
		names := make([]string, len(players))
		for i, p := range players {
			names[i] = p.username
		}
		data, err := json.Marshal(struct {
			Server  string   `json:"server"`
			Online  int      `json:"online"`
			Players []string `json:"players"`
		}{"Witcher Online", len(names), names})
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		writeUncached(w, "application/json; charset=utf-8", data)
	})
	return mux
}

func writeUncached(w http.ResponseWriter, contentType string, data []byte) {
	h := w.Header()
	h.Set("Content-Type", contentType)
	h.Set("Cache-Control", "no-store, no-cache, must-revalidate, proxy-revalidate, max-age=0, s-maxage=0")
	h.Set("Pragma", "no-cache")
	h.Set("Expires", "0")
	h.Set("Access-Control-Allow-Origin", "*")
	w.Write(data)
}

func statusSVG(count int, font string) string {
	const (
		title     = "Witcher Online"
		titleSize = 58
		countSize = 32
		padding   = 4
		titleY    = padding + 54
		countY    = titleY + 39
		height    = countY + 11
	)
	countText := fmt.Sprintf("%d players online", count)
	if count == 1 {
		countText = "1 player online"
	}
	width := max(textWidth(title, titleSize), textWidth(countText, countSize)) + padding*2

	fontFace := ""
	if font != "" {
		fontFace = "@font-face{font-family:'WitcherStatusFont';src:url('data:font/woff2;base64," + font +
			"') format('woff2');font-weight:normal;font-style:normal;}"
	}

	return fmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" width="%[1]d" height="%[2]d" viewBox="0 0 %[1]d %[2]d">`+
		`<defs><style>%[3]s`+
		`.text-outline{font-family:'WitcherStatusFont',Georgia,serif;stroke:#000000;stroke-width:2px;stroke-opacity:1;stroke-linejoin:round;paint-order:stroke fill;}`+
		`.title-text{font-size:%[4]dpx;fill:#ffffff;letter-spacing:1px;}`+
		`.count-text{font-size:%[5]dpx;fill:#f7ead0;letter-spacing:1px;}`+
		`</style></defs>`+
		`<text class="text-outline title-text" x="%[6]d" y="%[7]d">%[8]s</text>`+
		`<text class="text-outline count-text" x="%[6]d" y="%[9]d">%[10]s</text></svg>`,
		width, height, fontFace, titleSize, countSize, padding, titleY, title, countY, html.EscapeString(countText))
}

// textWidth estimates the rendered width; an SVG badge cannot measure its own text.
func textWidth(text string, fontSize int) int {
	width := 0.0
	for _, c := range text {
		factor := 0.58
		switch {
		case c == ' ', c == 'i', c == 'l', c == 'I', c == '!', c == '.', c == ',', c == '\'':
			factor = 0.28
		case c == 'W', c == 'M':
			factor = 0.82
		case c >= '0' && c <= '9':
			factor = 0.48
		}
		width += factor*float64(fontSize) + 1
	}
	return int(math.Ceil(width)) + 4
}
