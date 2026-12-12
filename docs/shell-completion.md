# Shell completion

Deco can complete its commands and arguments in Bash.

## Bash

Bash 4 or later is required. Add this line to `~/.bashrc`:

```sh
source <(deco completion bash)
```

If the `bash-completion` package is installed, you can instead save the script
where it is loaded on first use. The [install script](installation.md#install-script)
does this with `--completion`. Repeat this after upgrading Deco:

```sh
mkdir -p ~/.local/share/bash-completion/completions
deco completion bash > ~/.local/share/bash-completion/completions/deco
```

## What is completed

Besides commands, options and fixed values such as those of `--format`, Deco
completes:

- project names after `-p` and `--project`, from the containers Deco manages
- action names after `deco run`, from the project `deco run` would use,
  including one selected with `-p` or `--project-dir`
- template names after `deco init --template`
- directories after `--project-dir` and `deco init`
- host file names after `--`, as in `deco exec -- cat src/`

Options are offered once you type `-`.

Project names need Podman, and action names need a valid configuration, but
not trust. When they aren't available, nothing is offered and no error is
shown. After an argument that contains `:`, which Bash splits into separate
words, completion may offer nothing.
