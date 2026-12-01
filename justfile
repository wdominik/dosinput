# dosinput: build, test and lint. Needs nasm; the test needs dosbox-x on PATH
# and uv (which brings its own Python 3.14).

build_dir := justfile_directory() / "build"

# Assemble DOSINPUT.COM, and the test's witness EVLOG.COM, into build/.
build:
    mkdir -p {{build_dir}}
    nasm -f bin -Werror -o {{build_dir}}/DOSINPUT.COM src/dosinput.asm
    nasm -f bin -Werror -o {{build_dir}}/EVLOG.COM tests/evlog.asm

# Replay tests/basic.txt and tests/motion.txt into EVLOG.COM twice each, feed DOSINPUT broken scripts, and check the trace build.
test: build
    uv run tests/run.py {{build_dir}}
    uv run tests/test_trace.py

# Lint and format-check the test runner and the trace decoder.
lint:
    uvx ruff check tests tools
    uvx ruff format --check tests tools

clean:
    rm -rf {{build_dir}}
