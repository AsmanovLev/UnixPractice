// Package work — общая полезная нагрузка: детерминированная, но не бесплатная.
package work

import (
	"crypto/sha256"
	"encoding/hex"
)

// Iterations — сколько раз прогоняется цепочка SHA-256.
// Значение одинаково у всех процессов, поэтому результат проверяем.
const Iterations = 20000

// Compute возвращает hex(SHA256^Iterations(payload)).
func Compute(payload string) string {
	sum := sha256.Sum256([]byte(payload))
	for i := 0; i < Iterations; i++ {
		sum = sha256.Sum256(sum[:])
	}
	return hex.EncodeToString(sum[:])
}

// Verify проверяет результат, посчитанный другим процессом.
func Verify(payload, want string) bool {
	return Compute(payload) == want
}
