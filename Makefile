.DEFAULT_GOAL := build
.SUFFIXES:

.PHONY: FORCE run
FORCE:

# mise reserves "run" for its task runner.
run:
	@mise run run

build: FORCE
Makefile: ;

%: FORCE
	@mise "$@"
