# Documentation rule

- `doc/codebase.md` explains what every code file does and how the files work
  together, with tables and diagrams. Update it in the same change whenever a
  code file is added, removed, renamed or given a different job.

# Language rule

- App code, tools and test harnesses: Zig.
- GPU kernels: CUDA.
- C++ only where another tool forces it. Say why at the top of the file.
