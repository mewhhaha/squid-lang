// Closed-loop HTTP/1.1 load driver. Each worker keeps one request in flight.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"sort"
	"time"
)

type request struct {
	Method string
	Path   string
	Range  string
	Status int
	Bytes  int64
}

type sample struct {
	latency []time.Duration
	bytes   int64
}

func worker(client *http.Client, base string, requests []request, first, count int) (sample, error) {
	result := sample{latency: make([]time.Duration, 0, count)}
	for i := range count {
		expected := requests[(first+i)%len(requests)]
		req, err := http.NewRequest(expected.Method, base+expected.Path, nil)
		if err != nil {
			return result, err
		}
		if expected.Range != "" {
			req.Header.Set("Range", expected.Range)
		}
		started := time.Now()
		response, err := client.Do(req)
		if err != nil {
			return result, err
		}
		length, err := io.Copy(io.Discard, response.Body)
		response.Body.Close()
		if err != nil {
			return result, err
		}
		if response.StatusCode != expected.Status || length != expected.Bytes {
			return result, fmt.Errorf("%s %s: got %d with %d bytes, want %d with %d bytes", expected.Method, expected.Path, response.StatusCode, length, expected.Status, expected.Bytes)
		}
		result.latency = append(result.latency, time.Since(started))
		result.bytes += length
	}
	return result, nil
}

func main() {
	base := flag.String("base", "", "loopback server URL")
	plan := flag.String("plan", "", "JSON request list")
	workers := flag.Int("workers", 1, "parallel closed-loop clients")
	count := flag.Int("count", 10000, "total HTTP requests")
	flag.Parse()
	data, err := os.ReadFile(*plan)
	if err != nil {
		log.Fatal(err)
	}
	var requests []request
	if err := json.Unmarshal(data, &requests); err != nil {
		log.Fatal(err)
	}
	if *workers <= 0 || *count < *workers || len(requests) == 0 {
		log.Fatal("expected requests and a positive request count at least as large as the worker count")
	}
	transport := &http.Transport{
		DisableCompression:  true,
		MaxIdleConnsPerHost: *workers,
		MaxConnsPerHost:     *workers,
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{
		Transport: transport,
		Timeout:   10 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	results := make(chan sample, *workers)
	started := time.Now()
	for i := range *workers {
		first := *count * i / *workers
		next := *count * (i + 1) / *workers
		go func() {
			s, err := worker(client, *base, requests, first, next-first)
			if err != nil {
				log.Fatal(err)
			}
			results <- s
		}()
	}
	latency := make([]time.Duration, 0, *count)
	var bytes int64
	for range *workers {
		result := <-results
		latency = append(latency, result.latency...)
		bytes += result.bytes
	}
	wall := time.Since(started).Seconds()
	sort.Slice(latency, func(i, j int) bool { return latency[i] < latency[j] })
	us := func(percentile int) float64 {
		index := (len(latency)*percentile+99)/100 - 1
		return float64(latency[index]) / float64(time.Microsecond)
	}
	if err := json.NewEncoder(os.Stdout).Encode(map[string]any{
		"seconds": wall, "requests": *count, "requests_per_second": float64(*count) / wall,
		"body_bytes": bytes, "p50_us": us(50), "p99_us": us(99),
	}); err != nil {
		log.Fatal(err)
	}
}
