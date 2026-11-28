package work

import (
	"crypto/sha256"
	"encoding/hex"
)

const Iterations = 20000

func Compute(payload string) string {
	sum := sha256.Sum256([]byte(payload))
	for i := 0; i < Iterations; i++ {
		sum = sha256.Sum256(sum[:])
	}
	return hex.EncodeToString(sum[:])
}

func Verify(payload, want string) bool {
	return Compute(payload) == want
}
