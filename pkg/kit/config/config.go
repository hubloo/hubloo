// Package config loads configuration structs from the environment. It is the one package allowed
// to read the environment: every other package receives its configuration through a struct.
package config

import (
	"fmt"

	"github.com/caarlos0/env/v11"
)

// Load fills a new T from the environment, through the env and envDefault tags of its fields.
func Load[T any]() (T, error) {
	var cfg T
	if err := env.Parse(&cfg); err != nil {
		return cfg, fmt.Errorf("load the configuration: %w", err)
	}
	return cfg, nil
}
