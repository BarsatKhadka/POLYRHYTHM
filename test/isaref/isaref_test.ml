(* isaref drift test (D2): regenerate the ISA reference from the Isa definition
   and assert it is byte-for-byte equal to the committed docs/isa_reference.md.
   If they disagree, CI fails -- the manual cannot silently drift from the ISA.

   `dune runtest` runs in a sandbox where a (copy ...) rule provides the
   committed doc as [committed_isa_reference.md]; `dune exec` runs from the
   project root where it lives at docs/isa_reference.md. We try both.

   To regenerate after an intentional ISA change:
     dune exec ./tools/isa_doc/isa_doc.exe > docs/isa_reference.md *)

let candidate_paths =
  [ "committed_isa_reference.md"
  ; "docs/isa_reference.md"
  ; "../../docs/isa_reference.md"
  ]

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let read_committed () =
  match List.find_opt Sys.file_exists candidate_paths with
  | Some p -> read_file p
  | None ->
    Printf.eprintf "isaref: could not find the committed reference (tried: %s)\n"
      (String.concat ", " candidate_paths);
    exit 2

(* report the first differing line, to make drift easy to diagnose *)
let first_diff a b =
  let la = String.split_on_char '\n' a and lb = String.split_on_char '\n' b in
  let rec go n = function
    | x :: xs, y :: ys -> if x = y then go (n + 1) (xs, ys) else Some (n, x, y)
    | [], [] -> None
    | x :: _, [] -> Some (n, x, "<end of committed file>")
    | [], y :: _ -> Some (n, "<end of generated text>", y)
  in
  go 1 (la, lb)

let () =
  let generated = Isa_ref.generate () in
  let committed = read_committed () in
  if generated = committed then
    print_endline "isaref: docs/isa_reference.md matches the Isa definition."
  else begin
    prerr_endline
      "isaref: docs/isa_reference.md is STALE -- it disagrees with lib/isa/isa.ml.";
    (match first_diff committed generated with
     | Some (n, c, g) ->
       Printf.eprintf "  first difference at line %d:\n" n;
       Printf.eprintf "    committed: %s\n" c;
       Printf.eprintf "    generated: %s\n" g
     | None ->
       prerr_endline "  (files differ only in trailing content / length)");
    prerr_endline
      "  regenerate with: dune exec ./tools/isa_doc/isa_doc.exe > docs/isa_reference.md";
    exit 1
  end
