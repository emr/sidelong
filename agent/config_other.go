//go:build !windows

package main

func sharedFolder() string { return "" }

func isReplaced() bool { return false }

func retire() {}
