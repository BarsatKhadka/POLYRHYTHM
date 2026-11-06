(* clocked_emit_rx/gen.ml -- EMIT-ONLY clocked + UART9 firmwares for the _rx transceiver
   thread0 (pin0). The single-thread loopback versions interleave a SAMPLE read-back
   (40-50 words) and overflow the transceiver's 32-word per-thread slot, truncating the
   high bits. The sigrok decode only uses the EMITTED data line + a reconstructed clock,
   so an emit-only firmware (one SET per bit, no SAMPLE) is sufficient and fits. *)
open Isa
let drv = 0
let lvl b = if b land 1 = 1 then High else Low
let hexout dir name prog =
  let oc = open_out (Filename.concat dir (name ^ ".hex")) in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog; close_out oc;
  (name, Array.length prog)
(* clocked: nb bits MSB-first, one SET per bit at period P ticks; lead idle-low *)
let clocked_emit ~msb nb pticks value =
  let p = ref [] in let add i = p := i :: !p in
  (* no lead: first SET fires at run (now=0); the reconstructed clock's first sample
     (MARK + P/2) lands in the first bit's centre. Emit order matches the decode bitorder:
     msb-first emits bit[nb-1] first; lsb-first emits bit[0] first. *)
  let order = if msb then List.init nb (fun k -> nb-1-k) else List.init nb (fun k -> k) in
  List.iter (fun i -> add (set ~delay:pticks ~pin:drv (lvl ((value lsr i) land 1)))) order;
  let s = List.length !p in add (setc ~counter:0 1); add (brnz ~counter:0 ~target:s);
  Array.of_list (List.rev !p)
(* UART: a few idle-high bits so sigrok establishes idle, start(low), nb data LSB-first,
   stop(high), period P ticks *)
let uart_emit nb pticks value =
  let p = ref [] in let add i = p := i :: !p in
  for _ = 1 to 3 do add (set ~delay:pticks ~pin:drv High) done;  (* idle lead *)
  add (set ~delay:pticks ~pin:drv Low);                 (* start *)
  for i = 0 to nb-1 do add (set ~delay:pticks ~pin:drv (lvl ((value lsr i) land 1))) done;
  for _ = 1 to 2 do add (set ~delay:pticks ~pin:drv High) done;  (* stop + idle *)
  let s = List.length !p in add (setc ~counter:0 1); add (brnz ~counter:0 ~target:s);
  Array.of_list (List.rev !p)
let () =
  let dir = Sys.argv.(1) in
  List.iter (fun v -> ignore (hexout dir (Printf.sprintf "spi12_msb_%x" v) (clocked_emit ~msb:true 12 20 v)))
    [0;0xfff;0x555;0xaaa;0xabc;1;0x800];
  List.iter (fun v -> ignore (hexout dir (Printf.sprintf "clk_word12_lsb_%x" v) (clocked_emit ~msb:false 12 20 v)))
    [0;0xfff;0x555;0xaaa;0xabc;1;0x800];
  List.iter (fun v -> ignore (hexout dir (Printf.sprintf "uart9_modbus_%x" v) (uart_emit 9 40 (v land 0x1ff))))
    [0xabc;0xfff;0x555;0xaaa;1;0x800];
  Printf.printf "emit-only: spi12(%d w) clk_word12_lsb(%d w) uart9(%d w) in %s\n"
    (Array.length (clocked_emit ~msb:true 12 20 0)) (Array.length (clocked_emit ~msb:false 12 20 0))
    (Array.length (uart_emit 9 40 0)) dir
