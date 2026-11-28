// api — управляющий контейнер (публичный интерфейс сервиса).
//
//	POST /jobs            {"payload": "..."}  -> {"id": "1"}   (задача в брокер)
//	GET  /jobs/{id}                            -> JobView (с проверкой результата)
//	GET  /stats                                -> Stats
//	GET  /healthz
//
// Результат, пришедший от воркера, проверяется независимым пересчётом —
// клиенту видно, что вычисление корректно (поле verified).
package main

import (
	"bytes"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"strings"
	"time"

	"lab4/internal/wire"
	"lab4/internal/work"
)

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	if v != nil {
		_ = json.NewEncoder(w).Encode(v)
	}
}

func main() {
	brokerURL := flag.String("broker", env("BROKER_URL", "http://broker:9000"), "адрес брокера")
	listen := flag.String("listen", env("API_ADDR", ":8080"), "адрес прослушивания")
	flag.Parse()

	client := &http.Client{Timeout: 30 * time.Second}

	brokerGet := func(path string, out any) (error) {
		resp, err := client.Get(*brokerURL + path)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			return fmt.Errorf("брокер ответил %s", resp.Status)
		}
		return json.NewDecoder(resp.Body).Decode(out)
	}

	mux := http.NewServeMux()

	mux.HandleFunc("/jobs", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "нужен POST", http.StatusMethodNotAllowed)
			return
		}
		var in struct {
			Payload string `json:"payload"`
		}
		if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
			http.Error(w, "плохой JSON: "+err.Error(), http.StatusBadRequest)
			return
		}
		body, _ := json.Marshal(map[string]string{"payload": in.Payload})
		resp, err := client.Post(*brokerURL+"/tasks", "application/json", bytes.NewReader(body))
		if err != nil {
			http.Error(w, "брокер недоступен: "+err.Error(), http.StatusBadGateway)
			return
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			http.Error(w, "брокер ответил "+resp.Status, http.StatusBadGateway)
			return
		}
		var out struct {
			ID string `json:"id"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&out)
		writeJSON(w, http.StatusOK, map[string]string{"id": out.ID})
	})

	mux.HandleFunc("/jobs/", func(w http.ResponseWriter, r *http.Request) {
		id := strings.TrimPrefix(r.URL.Path, "/jobs/")
		var t wire.Task
		if err := brokerGet("/jobs/"+id, &t); err != nil {
			http.Error(w, "брокер недоступен или задачи нет", http.StatusBadGateway)
			return
		}
		view := wire.JobView{ID: t.ID, Status: t.Status, Worker: t.Worker, Result: t.Result}
		if t.Status == "done" {
			view.Verified = work.Verify(t.Payload, t.Result)
		}
		writeJSON(w, http.StatusOK, view)
	})

	mux.HandleFunc("/stats", func(w http.ResponseWriter, r *http.Request) {
		var s wire.Stats
		if err := brokerGet("/stats", &s); err != nil {
			http.Error(w, "брокер недоступен", http.StatusBadGateway)
			return
		}
		writeJSON(w, http.StatusOK, s)
	})

	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		var s wire.Stats
		if err := brokerGet("/stats", &s); err != nil {
			http.Error(w, "брокер недоступен", http.StatusServiceUnavailable)
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})

	srv := &http.Server{Addr: *listen, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	log.Printf("api: слушаю %s, брокер %s", *listen, *brokerURL)
	log.Fatal(srv.ListenAndServe())
}
