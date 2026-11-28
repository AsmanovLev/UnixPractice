// Package wire — общие структуры обмена между контейнерами.
package wire

// Task — единица работы в очереди брокера.
type Task struct {
	ID       string  `json:"id"`
	Payload  string  `json:"payload"`
	Status   string  `json:"status"` // queued | running | done | failed
	Worker   string  `json:"worker,omitempty"`
	Result   string  `json:"result,omitempty"`
	Started  float64 `json:"started,omitempty"`
	Done     float64 `json:"done,omitempty"`
	Attempts int     `json:"attempts,omitempty"`
}

// Stats — сводка брокера.
type Stats struct {
	Queued    int      `json:"queued"`
	Running   int      `json:"running"`
	Done      int      `json:"done"`
	Failed    int      `json:"failed"`
	Submitted int      `json:"submitted"`
	Requeued  int      `json:"requeued"`
	Workers   []string `json:"workers"`
}

// JobView — ответ api-контейнера клиенту.
type JobView struct {
	ID       string `json:"id"`
	Status   string `json:"status"`
	Worker   string `json:"worker,omitempty"`
	Result   string `json:"result,omitempty"`
	Verified bool   `json:"verified"`
}

// ComputeReply — ответ воркера на синхронный запрос.
type ComputeReply struct {
	Worker string `json:"worker"`
	Result string `json:"result"`
	MS     int64  `json:"ms"`
}
