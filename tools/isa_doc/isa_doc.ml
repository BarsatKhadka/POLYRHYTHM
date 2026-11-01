(* isa_doc.ml -- D2 generator entry point.
   Prints the Markdown ISA reference (derived from the Isa module) to stdout.
   Regenerate the committed manual with:
     dune exec ./tools/isa_doc/isa_doc.exe > docs/isa_reference.md *)

let () = print_string (Isa_ref.generate ())
