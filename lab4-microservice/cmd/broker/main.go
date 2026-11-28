// broker — очередь задач и хранилище результатов.
//
// HTTP API:
//
//	POST /tasks            {"payload": "..."}          -> {"id": "..."}
//	GET  /task?timeout=5                               -> 200 Task | 204
//	POST /result           {"id": "...", ...}          -> 200
//	GET  /jobs/{id}                                    -> Task
//	GET  /stats                                        -> Stats
//	GET  /healthz                                      -> ok
//
// Состояние хранится в памяти: брокер — единственная точка, где известны
// все задачи, поэтому реплики воркеров могут быть любыми и в любом количестве.
package main

import (
	"encoding/json"
	"flag"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"lab4/internal/wire"
)

type broker struct {
	mu          sync.Mutex
	seq         int64
	tasks       map[string]*wire.Task
	queue       chan string
	workers     map[string]bool
	submitted   int
	requeued    int
	lease       time.Duration
	maxAttempts int
}

func newBroker(lease time.Duration, maxAttempts int) *broker {
	return &broker{
		tasks:       make(map[string]*wire.Task),
		queue:       make(chan string, 100000),
		workers:     make(map[string]bool),
		lease:       lease,
		maxAttempts: maxAttempts,
	}
}

// reap возвращает в очередь задачи, которые взял воркер, но не успел сдать
// за leaseSeconds: так отказ реплики не теряет работу.
func (b *broker) reap() {
	for {
		time.Sleep(time.Second)
		now := float64(time.Now().UnixNano()) / 1e9
		var requeue []string

		b.mu.Lock()
		for id, t := range b.tasks {
			if t.Status != "running" || now-t.Started <= b.lease.Seconds() {
				continue
			}
			if t.Attempts >= b.maxAttempts {
				t.Status = "failed"
				log.Printf("broker: задача %s провалена (попыток %d)", id, t.Attempts)
				continue
			}
			t.Status = "queued"
			t.Worker = ""
			b.requeued++
			requeue = append(requeue, id)
		}
		b.mu.Unlock()

		for _, id := range requeue {
			b.queue <- id
			log.Printf("broker: задача %s возвращена в очередь (воркер не успел)", id)
		}
	}
}

func (b *broker) add(payload string) string {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.seq++
	id := strconv.FormatInt(b.seq, 10)
	b.tasks[id] = &wire.Task{ID: id, Payload: payload, Status: "queued"}
	b.submitted++
	return id
}

func (b *broker) claim(timeout time.Duration, worker string) (*wire.Task, bool) {
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	for {
		select {
		case id := <-b.queue:
			b.mu.Lock()
			t, ok := b.tasks[id]
			if !ok || t.Status != "queued" {
				b.mu.Unlock()
				continue
			}
			t.Status = "running"
			t.Started = float64(time.Now().UnixNano()) / 1e9
			t.Attempts++
			if worker != "" {
				t.Worker = worker
			}
			cp := *t
			b.mu.Unlock()
			return &cp, true
		case <-timer.C:
			return nil, false
		}
	}
}

func (b *broker) finish(id, worker, result string) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	t, ok := b.tasks[id]
	if !ok {
		return false
	}
	t.Status = "done"
	t.Worker = worker
	t.Result = result
	t.Done = float64(time.Now().UnixNano()) / 1e9
	b.workers[worker] = true
	return true
}

func (b *broker) get(id string) (*wire.Task, bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	t, ok := b.tasks[id]
	if !ok {
		return nil, false
	}
	cp := *t
	return &cp, true
}

func (b *broker) stats() wire.Stats {
	b.mu.Lock()
	defer b.mu.Unlock()
	var s wire.Stats
	s.Submitted = b.submitted
	for _, t := range b.tasks {
		switch t.Status {
		case "queued":
			s.Queued++
		case "running":
			s.Running++
		case "done":
			s.Done++
		case "failed":
			s.Failed++
		}
	}
	s.Requeued = b.requeued
	for w := range b.workers {
		s.Workers = append(s.Workers, w)
	}
	return s
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	if v != nil {
		_ = json.NewEncoder(w).Encode(v)
	}
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func main() {
	listen := flag.String("listen", env("BROKER_ADDR", ":9000"), "адрес прослушивания")
	leaseEnv := 12
	if v := os.Getenv("LEASE_SECONDS"); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			leaseEnv = n
		}
	}
	lease := flag.Duration("lease", time.Duration(leaseEnv)*time.Second, "через сколько возвращать задачу в очередь, если воркер не отчитался")
	maxAttempts := flag.Int("attempts", 3, "сколько попыток даётся задаче")
	flag.Parse()

	b := newBroker(*lease, *maxAttempts)
	go b.reap()
	mux := http.NewServeMux()

	mux.HandleFunc("/tasks", func(w http.ResponseWriter, r *http.Request) {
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
		id := b.add(in.Payload)
		b.queue <- id
		writeJSON(w, http.StatusOK, map[string]string{"id": id})
	})

	mux.HandleFunc("/task", func(w http.ResponseWriter, r *http.Request) {
		timeout := 5 * time.Second
		if v := r.URL.Query().Get("timeout"); v != "" {
			if f, err := strconv.ParseFloat(v, 64); err == nil {
				timeout = time.Duration(f * float64(time.Second))
			}
		}
		t, ok := b.claim(timeout, r.URL.Query().Get("worker"))
		if !ok {
			writeJSON(w, http.StatusNoContent, nil)
			return
		}
		writeJSON(w, http.StatusOK, t)
	})

	mux.HandleFunc("/result", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "нужен POST", http.StatusMethodNotAllowed)
			return
		}
		var in struct {
			ID     string `json:"id"`
			Worker string `json:"worker"`
			Result string `json:"result"`
		}
		if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
			http.Error(w, "плохой JSON: "+err.Error(), http.StatusBadRequest)
			return
		}
		if !b.finish(in.ID, in.Worker, in.Result) {
			http.Error(w, "нет такой задачи", http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})

	mux.HandleFunc("/jobs/", func(w http.ResponseWriter, r *http.Request) {
		id := strings.TrimPrefix(r.URL.Path, "/jobs/")
		t, ok := b.get(id)
		if !ok {
			http.Error(w, "нет такой задачи", http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, t)
	})

	mux.HandleFunc("/stats", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, b.stats())
	})

	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})

	srv := &http.Server{Addr: *listen, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	log.Printf("broker: слушаю %s", *listen)
	log.Fatal(srv.ListenAndServe())
}
