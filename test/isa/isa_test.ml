(* Layer-0 self-check: the one definition round-trips, and it matches the
   worked example documented in architecture.md S4.  Run: dune runtest. *)

let fails = ref 0
let check name cond =
  if not cond then (Printf.eprintf "FAIL: %s\n" name; incr fails)

(* decode (encode i) = i for every instruction we can build. *)
let roundtrip i =
  let w = Isa.encode i in
  check (Printf.sprintf "roundtrip %s -> 0x%08X" (Isa.to_string i) w) (Isa.decode w = i)

(* UART TX v3 from verbs.md, written in the real encoding. pin 0 = TX. *)
let uart_tx_program =
  Isa.[
    load 0x55;                              (* byte to send            *)
    setc ~counter:0 7;                      (* 8 data bits             *)
    set ~pin:0 ~delay:433 Low;              (* start bit, then hold    *)
    shift ~pin:0 ();                        (* loop (index 3): data bit*)
    brnz ~counter:0 ~target:3;              (* -> loop                 *)
    set ~pin:0 ~delay:433 High;             (* stop bit                *)
  ]

let () =
  List.iter roundtrip uart_tx_program;

  (* architecture.md S4 worked example: "SET p3, 0 [434]" = 0x130001B2 *)
  check "arch S4 worked example = 0x130001B2"
    (Isa.encode (Isa.set ~pin:3 ~delay:434 Isa.Low) = 0x130001B2);

  (* every opcode survives the num round-trip *)
  List.iter
    (fun op -> check ("opcode " ^ Isa.mnemonic op)
        (Isa.opcode_of_int (Isa.opcode_to_int op) = op))
    Isa.all_opcodes;

  Printf.printf "UART TX v3 (%d instructions):\n" (List.length uart_tx_program);
  List.iteri
    (fun k i -> Printf.printf "  %2d  %-24s  0x%08X\n" k (Isa.to_string i) (Isa.encode i))
    uart_tx_program;

  if !fails = 0 then print_endline "isa: all checks passed."
  else (Printf.eprintf "isa: %d check(s) failed.\n" !fails; exit 1)
