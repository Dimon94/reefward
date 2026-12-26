//go:build unix

package main

import "syscall"

const indexFlags = syscall.O_NOFOLLOW | syscall.O_NONBLOCK
