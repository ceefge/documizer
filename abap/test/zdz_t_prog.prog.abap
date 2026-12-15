*&---------------------------------------------------------------------*
*& Report ZDZ_T_PROG - test fixture for ZDZ_REMOTE_SRC_COMPARE
*& Do not change: the unit tests of ZDZ_REMOTE_SRC_COMPARE rely on it.
*&---------------------------------------------------------------------*
REPORT zdz_t_prog.

INCLUDE zdz_t_prog_i01.
INCLUDE zdz_t_prog_empty.

START-OF-SELECTION.
  PERFORM do_it.
