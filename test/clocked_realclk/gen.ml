(* clocked_realclk/gen.ml -- real-clock SPI-master emit on thread 0: DATA on pin0, a real
   SCK on pin1 (thread 0 owns pins 0,1 on the bm transceiver). Per bit (MSB-first): drive
   data, raise clock (sample edge), lower clock -- all via timed SET appointments, so the
   clock edges land at time-base times and are UNAFFECTED by the 3-phase fetch rate. sigrok
   spi then decodes with the chip's OWN clock (no reconstruction), robust under any fetch.
   usage: gen <dir> *)
open Isa
let dat = 0 and clk = 1 and d = 4
let lvl b = if b land 1 = 1 then High else Low
let hexout dir name prog =
  let oc = open_out (Filename.concat dir (name ^ ".hex")) in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog; close_out oc
let emit_byte nb value =
  let p = ref [] in let add i = p := i :: !p in
  for k = nb - 1 downto 0 do
    add (set ~delay:d ~pin:dat (lvl (value lsr k)));  (* data stable *)
    add (set ~delay:d ~pin:clk High);                 (* SCK rises -> sample *)
    add (set ~delay:d ~pin:clk Low)                   (* SCK falls *)
  done;
  let s = List.length !p in add (setc ~counter:0 1); add (brnz ~counter:0 ~target:s);
  Array.of_list (List.rev !p)
let () =
  let dir = Sys.argv.(1) in
  List.iter (fun v -> hexout dir (Printf.sprintf "rc8_%02x" v) (emit_byte 8 v))
    [0;0xff;0x55;0xaa;0x53;0xc3;0x80;1];
  Printf.printf "real-clock SPI emit: 8-bit, %d words each -> %s\n"
    (Array.length (emit_byte 8 0)) dir
