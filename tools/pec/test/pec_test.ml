(* pec_test.ml -- every example .pasm must (1) build to a CERTIFIED image and
   (2) round-trip: encode . decode = identity, and the disassembly re-assembles
   to the identical 32-bit words. This is the D1 guarantee a loader relies on:
   an emitted image is certified timely and is a faithful image of its source. *)

let fails = ref 0
let check name c =
  Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name;
  if not c then incr fails

let examples = [ "uart.pasm"; "spi.pasm"; "recognizer.pasm"; "host_demo.pasm" ]

let () =
  Printf.printf "=== pec: examples build certified + round-trip ===\n";
  let certified = ref 0 in
  List.iter
    (fun ex ->
      let prog =
        try Pec_core.assemble_file ex
        with Pec_core.Parse_error m -> Printf.printf "  parse error in %s: %s\n" ex m; incr fails; [||]
      in
      (* 1. certifies (A2 holds) -- a build would emit it *)
      let ok, slack, _reactive, _bad = Pec_core.certify prog in
      check (Printf.sprintf "%-16s certifies (worst slack = %s)" ex
               (if slack = max_int then "n/a" else string_of_int slack)) ok;
      if ok then incr certified;
      (* 2. encode . decode = identity for every word *)
      let words = Array.map Isa.encode prog in
      let rt_ok =
        Array.for_all (fun w -> Isa.encode (Isa.decode w) = w) words
      in
      check (Printf.sprintf "%-16s encode . decode = id (%d words)" ex (Array.length words)) rt_ok;
      (* 3. disassembly re-assembles to the identical words *)
      let dis_src =
        Array.to_list prog |> List.map Pec_core.dis_line |> String.concat "\n"
      in
      let reasm =
        try Array.map Isa.encode (Pec_core.assemble_string dis_src)
        with Pec_core.Parse_error m ->
          Printf.printf "  dis of %s did not re-parse: %s\n" ex m; [||]
      in
      check (Printf.sprintf "%-16s dis -> asm reproduces words" ex) (reasm = words))
    examples;
  Printf.printf "%d/%d examples build to a certified image.\n" !certified (List.length examples);
  if !fails = 0 then
    Printf.printf "pec: all examples certified + round-trip clean.\n"
  else (Printf.eprintf "pec: %d checks FAILED\n" !fails; exit 1)
