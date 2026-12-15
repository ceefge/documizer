*&---------------------------------------------------------------------*
*& Report ZDZ_REMOTE_SRC_COMPARE
*&---------------------------------------------------------------------*
*& Mass comparison of source code (active version) between the local
*& system (e.g. B4D) and a target system (e.g. B4Q/B4P) via an RFC
*& destination from SM59.
*&
*& Selection: packages -> local TADIR (PROG, CLAS, INTF, FUGR)
*&            -> resolved down to include level
*&            -> local source (READ REPORT) vs. remote source
*&               (version management, same path as RSVRSRS3)
*&            The target system is read by INCLUDE NAME only. The
*&            package assignment in the target system is not used, so
*&            an object in a different package there is still found.
*&            Separately, the target TADIR is read per object (via
*&            RFC_READ_TABLE) to report a different package assignment
*&            or a missing TADIR entry. Such rows are always shown.
*& Output:    ALV with one status per include, hotspot -> RSVRSRS3
*&            Optional Markdown export (PC and/or application server)
*&            with a summary table and a unified diff of the RAW text
*&            for every include that differs or is missing in the
*&            target. Intended for human review and AI analysis.
*&
*& Dry run:   resolves the selection and counts objects/includes and
*&            local lines without reading anything from the target.
*&
*& VERIFIED on 14.12.2026 against RSVRSRS3 in S4H (release 758):
*&  (A1) Remote read: SVRS_GET_VERSION_REPS_40 with importing parameter
*&       DESTINATION (see method READ_REMOTE).
*&  (A2) Version number of the active version is '00000'.
*&  (A3) Parameter names of RSVRSRS3 (see method SHOW_DIFF).
*&  (A4) SVRS_COMPUTE_DELTA_REPS (used by RSVRSRS3, FORM GET_DELTA):
*&       NUMBER refers to the line in the OLD text; flag 'D' = old line
*&       deleted, 'I' = new line inserted before that old line,
*&       'U' = old line replaced (LINE holds the old text). Probed with
*&       a test class (old a..f vs. new with delete/insert/update).
*&  (A5) FIX after the first B4D/B4Q run: SVRS_GET_VERSION_REPS_40
*&       (object type REPS) returns NO_VERSION (message EU 530) for
*&       class and interface includes (...====CP/CU/CM001 etc.), so all
*&       of them were wrongly reported as MISSING. Verified in S4H with
*&       CL_ABAP_TYPEDESCR=============CP. Class/interface includes are
*&       now read with RPY_PROGRAM_READ (RFC-enabled, READ REPORT on the
*&       target, WITH_LOWERCASE = 'X' - otherwise the source is
*&       converted to upper case). For programs and function groups a
*&       NO_VERSION from version management is double-checked with
*&       RPY_PROGRAM_READ before MISSING is reported. Column 'Read via'
*&       shows the path (VRS = version management, RPY = RPY_PROGRAM_READ).
*&       RPY_PROGRAM_READ checks S_DEVELOP display authorization.
*&  (A6) FIX after the second B4D/B4Q run: method include names
*&       (...CM001, CM00E, ...) are assigned per system via TMDIR
*&       (METHODINDX, encoded base 36). The same method can be CM001 in
*&       B4D and CM004 in B4Q. Method includes are therefore matched by
*&       METHOD NAME: the target TMDIR is read via RFC_READ_TABLE and the
*&       target include name is built from its METHODINDX. The encoding
*&       is self-checked against CL_OO_CLASSNAME_SERVICE in the local
*&       system; if it does not match, mapping is switched off.
*&       Includes CS and CT are skipped (CL_OO_CLASSNAME_SERVICE: "CS =
*&       complete source - currently not used", "CT = used internally to
*&       store compiler optimizations"). A local include that is missing
*&       in the target and contains only comments/blank lines gets the
*&       status MISSING (EMPTY) instead of MISSING IN TARGET.
*&  (A7) After the third B4D/B4Q run: an object without TADIR entry in
*&       the target whose includes are all missing there is reported as
*&       ONE row OBJECT MISSING (export: one section with the include
*&       list; source only with P_XMSRC). If only comment lines differ,
*&       the status is DIFFERENT (COMMENTS), e.g. the generation date in
*&       table maintenance includes (not with P_COMM, then it is EQUAL).
*&
*& Testability: all access to the target system goes through the local
*& interface LIF_TARGET (production: LCL_RFC_TARGET). ABAP Unit tests at
*& the end of the report use a fake target (LTC_COMPARE) and a real RFC
*& loopback to the own system with destination NONE (LTC_LOOPBACK). They
*& need the fixtures ZDZ_T_PROG, ZDZ_T_PROG_I01, ZDZ_T_PROG_EMPTY,
*& ZCL_DZ_T_CLASS and ZIF_DZ_T_INTF (sources in abap/test of the repo).
*& Run the tests in the development system only (e.g. S4H via ADT).
*& Language level: keep to ABAP 7.57 (B4D), development is on 7.58.
*&
*& Out of scope (version 1): objects that exist only in the target
*& system; DDIC; screens; text elements; customizing.
*&---------------------------------------------------------------------*
REPORT zdz_remote_src_compare.

TABLES tadir.
DATA gv_incl     TYPE progname.
DATA gv_fname    TYPE string.
DATA gv_fpath    TYPE string.
DATA gv_ffull    TYPE string.
DATA gv_faction  TYPE i.

*----------------------------------------------------------------------*
* Selection screen
*----------------------------------------------------------------------*
SELECTION-SCREEN BEGIN OF BLOCK b1 WITH FRAME TITLE TEXT-b01.
  PARAMETERS     p_dest TYPE rfcdest OBLIGATORY.
  SELECT-OPTIONS s_devc FOR tadir-devclass OBLIGATORY.
  SELECT-OPTIONS s_type FOR tadir-object.
  SELECT-OPTIONS s_name FOR tadir-obj_name.
  SELECT-OPTIONS s_incl FOR gv_incl.
  PARAMETERS     p_max  TYPE i DEFAULT 500. " Max. number of objects (0 = no limit)
  PARAMETERS     p_dry  AS CHECKBOX DEFAULT ' '. " Dry run: count only, no remote read
SELECTION-SCREEN END OF BLOCK b1.

SELECTION-SCREEN BEGIN OF BLOCK b2 WITH FRAME TITLE TEXT-b02.
  PARAMETERS p_trail AS CHECKBOX DEFAULT 'X'. " Ignore trailing blanks
  PARAMETERS p_blank AS CHECKBOX DEFAULT 'X'. " Ignore blank lines
  PARAMETERS p_case  AS CHECKBOX DEFAULT ' '. " Ignore upper/lower case (literals too!)
  PARAMETERS p_comm  AS CHECKBOX DEFAULT ' '. " Ignore comment lines
  PARAMETERS p_equal AS CHECKBOX DEFAULT ' '. " Show identical includes
SELECTION-SCREEN END OF BLOCK b2.

SELECTION-SCREEN BEGIN OF BLOCK b3 WITH FRAME TITLE TEXT-b03.
  PARAMETERS p_xpc  TYPE string LOWER CASE. " Export file on PC (.md), dialog only
  PARAMETERS p_xsrv TYPE string LOWER CASE. " Export file on application server (.md)
  PARAMETERS p_ctx  TYPE i DEFAULT 3.       " Context lines around each change
  PARAMETERS p_xmax TYPE i DEFAULT 400.     " Max. diff lines per include (0 = no limit)
  PARAMETERS p_xmsrc AS CHECKBOX DEFAULT ' '. " Export source of objects missing in target
SELECTION-SCREEN END OF BLOCK b3.

INITIALIZATION.
  s_type[] = VALUE #( sign = 'I' option = 'EQ'
                      ( low = 'PROG' ) ( low = 'CLAS' )
                      ( low = 'INTF' ) ( low = 'FUGR' ) ).
  " Compare customer includes only. Add own namespaces (/XYZ/*) if needed.
  s_incl[] = VALUE #( sign = 'I' option = 'CP'
                      ( low = 'Z*' )     ( low = 'Y*' )
                      ( low = 'LZ*' )    ( low = 'LY*' )
                      ( low = 'SAPLZ*' ) ( low = 'SAPLY*' ) ).

AT SELECTION-SCREEN ON VALUE-REQUEST FOR p_xpc.
  cl_gui_frontend_services=>file_save_dialog(
    EXPORTING
      default_extension = 'md'
      default_file_name = 'source_compare.md'
      file_filter       = 'Markdown (*.md)|*.md|All files (*.*)|*.*'
    CHANGING
      filename          = gv_fname
      path              = gv_fpath
      fullpath          = gv_ffull
      user_action       = gv_faction
    EXCEPTIONS
      OTHERS            = 1 ).
  IF sy-subrc = 0 AND gv_faction = cl_gui_frontend_services=>action_ok.
    p_xpc = gv_ffull.
  ENDIF.

AT SELECTION-SCREEN.
  IF p_max < 0 OR p_ctx < 0 OR p_xmax < 0.
    MESSAGE 'Numeric limits must not be negative' TYPE 'E'.
  ENDIF.

*----------------------------------------------------------------------*
* Target system access: RFC in production, fake in unit tests
*----------------------------------------------------------------------*
INTERFACE lif_target.
  TYPES:
    BEGIN OF ty_read,
      source  TYPE string_table,
      unam    TYPE trdir-unam,
      udat    TYPE trdir-udat,
      subrc   TYPE sysubrc, " 0 found, 1 not found, 2 system failure, 3 communication failure, 4 other
      message TYPE char255,
      via     TYPE char3,   " VRS version management, RPY RPY_PROGRAM_READ
    END OF ty_read,
    BEGIN OF ty_tadir_info,
      subrc    TYPE sysubrc, " 0 found, 1 no TADIR entry, 4 read failed
      devclass TYPE devclass,
      message  TYPE string,
    END OF ty_tadir_info,
    BEGIN OF ty_tmdir,
      methodindx TYPE i,
      methodname TYPE seocpdname,
    END OF ty_tmdir,
    tt_tmdir TYPE STANDARD TABLE OF ty_tmdir WITH EMPTY KEY.

  "! Check the connection; returns an error text or initial
  METHODS connect RETURNING VALUE(rv_error) TYPE string.
  METHODS sysid RETURNING VALUE(rv_sysid) TYPE syst_sysid.
  METHODS read_include
    IMPORTING iv_include     TYPE progname
              iv_object      TYPE trobjtype
    RETURNING VALUE(rs_read) TYPE ty_read.
  METHODS read_tadir
    IMPORTING iv_object      TYPE trobjtype
              iv_obj_name    TYPE sobj_name
    RETURNING VALUE(rs_info) TYPE ty_tadir_info.
  METHODS read_tmdir
    IMPORTING iv_class TYPE seoclsname
    EXPORTING et_tmdir TYPE tt_tmdir
              ev_error TYPE string.
ENDINTERFACE.

CLASS lcl_rfc_target DEFINITION FINAL.
  PUBLIC SECTION.
    INTERFACES lif_target.
    "! iv_allow_self: only for the loopback unit test (destination NONE)
    METHODS constructor
      IMPORTING iv_dest       TYPE rfcdest
                iv_allow_self TYPE abap_bool DEFAULT abap_false.
  PRIVATE SECTION.
    DATA mv_dest       TYPE rfcdest.
    DATA mv_allow_self TYPE abap_bool.
    DATA mv_sysid      TYPE syst_sysid.
    METHODS read_vrs
      IMPORTING iv_include     TYPE progname
      RETURNING VALUE(rs_read) TYPE lif_target=>ty_read.
    METHODS read_rpy
      IMPORTING iv_include     TYPE progname
      RETURNING VALUE(rs_read) TYPE lif_target=>ty_read.
ENDCLASS.

CLASS ltc_compare DEFINITION DEFERRED.
CLASS ltc_loopback DEFINITION DEFERRED.

*----------------------------------------------------------------------*
* Application
*----------------------------------------------------------------------*
CLASS lcl_app DEFINITION FINAL FRIENDS ltc_compare ltc_loopback.
  PUBLIC SECTION.
    TYPES:
      BEGIN OF ty_result,
        icon       TYPE icon_d,
        status     TYPE char20,
        devclass   TYPE devclass,
        devclass_rem TYPE devclass,
        pkg_diff   TYPE abap_bool,
        object     TYPE trobjtype,
        obj_name   TYPE sobj_name,
        include    TYPE progname,
        lines_loc  TYPE i,
        lines_rem  TYPE i,
        first_diff TYPE i,
        unam_loc   TYPE trdir-unam,
        udat_loc   TYPE trdir-udat,
        unam_rem   TYPE trdir-unam,
        udat_rem   TYPE trdir-udat,
        message    TYPE char255,
        via        TYPE c LENGTH 3, " VRS version management, RPY RPY_PROGRAM_READ
        method     TYPE seocpdname,  " method name for method includes
        include_rem TYPE progname,   " include name in the target if different
      END OF ty_result,
      tt_result TYPE STANDARD TABLE OF ty_result WITH EMPTY KEY.

    CONSTANTS:
      c_equal   TYPE char20 VALUE 'EQUAL',
      c_diff    TYPE char20 VALUE 'DIFFERENT',
      c_missing TYPE char20 VALUE 'MISSING IN TARGET',
      c_error   TYPE char20 VALUE 'ERROR',
      c_empty   TYPE char20 VALUE 'MISSING (EMPTY)',
      c_planned TYPE char20 VALUE 'PLANNED (DRY RUN)',
      c_obj_miss  TYPE char20 VALUE 'OBJECT MISSING',
      c_diff_comm TYPE char20 VALUE 'DIFFERENT (COMMENTS)'.

    TYPES tt_tadir TYPE STANDARD TABLE OF tadir WITH EMPTY KEY.

    METHODS constructor IMPORTING io_target TYPE REF TO lif_target.
    METHODS run.
    "! Core comparison without UI (also used by the unit tests)
    METHODS compare_objects IMPORTING it_tadir TYPE tt_tadir.

  PRIVATE SECTION.
    TYPES tt_progname TYPE STANDARD TABLE OF progname WITH EMPTY KEY.
    TYPES:
      BEGIN OF ty_op,
        kind    TYPE c LENGTH 1, " ' ' equal, '-' target only, '+' local only
        old_no  TYPE i,          " line in target (old) text
        new_no  TYPE i,          " line in local (new) text
        old_pos TYPE i,          " for '+': last old line before this one
        new_pos TYPE i,          " for '-': last new line before this one
        text    TYPE string,
      END OF ty_op,
      tt_op TYPE STANDARD TABLE OF ty_op WITH EMPTY KEY,
      BEGIN OF ty_hunk,
        from TYPE i,
        to   TYPE i,
      END OF ty_hunk,
      tt_hunk TYPE STANDARD TABLE OF ty_hunk WITH EMPTY KEY,
      BEGIN OF ty_pkg,
        object       TYPE trobjtype,
        obj_name     TYPE sobj_name,
        devclass     TYPE devclass,
        devclass_rem TYPE devclass,
        state        TYPE c LENGTH 1, " F found, N no TADIR entry, U unknown
      END OF ty_pkg,
      tt_pkg TYPE STANDARD TABLE OF ty_pkg WITH EMPTY KEY,
      BEGIN OF ty_meth,
        incname TYPE progname,
        cpdname TYPE seocpdname,
      END OF ty_meth,
      BEGIN OF ty_pend,
        include TYPE progname,
        local   TYPE string_table,
        remote  TYPE string_table,
      END OF ty_pend,
      tt_pend TYPE STANDARD TABLE OF ty_pend WITH EMPTY KEY.

    DATA mo_target      TYPE REF TO lif_target.
    DATA mt_result      TYPE tt_result.
    DATA mt_done        TYPE HASHED TABLE OF progname WITH UNIQUE KEY table_line.
    DATA mv_remote_sid  TYPE syst_sysid.
    DATA mv_obj_total   TYPE i.
    DATA mv_obj_used    TYPE i.
    DATA mv_incl_count  TYPE i.
    DATA mv_export      TYPE abap_bool.
    DATA mt_export      TYPE string_table.
    DATA mv_export_no   TYPE i.
    DATA mv_export_info TYPE string.
    DATA mt_pkg_diff    TYPE tt_pkg.
    DATA mv_pkg_off     TYPE abap_bool.
    DATA mv_pkg_info    TYPE string.
    DATA mt_meth_loc    TYPE HASHED TABLE OF ty_meth WITH UNIQUE KEY incname.
    DATA mt_meth_rem    TYPE HASHED TABLE OF ty_meth WITH UNIQUE KEY cpdname.
    DATA mv_meth_rem_ok TYPE abap_bool.
    DATA mv_meth_off    TYPE abap_bool.
    DATA mv_meth_info   TYPE string.
    DATA mv_buffer      TYPE abap_bool. " export of the current object is buffered
    DATA mt_pending     TYPE tt_pend.

    METHODS get_includes
      IMPORTING is_tadir           TYPE tadir
      RETURNING VALUE(rt_includes) TYPE tt_progname.
    METHODS compare_include
      IMPORTING is_tadir   TYPE tadir
                is_pkg     TYPE ty_pkg
                iv_include TYPE progname.
    METHODS get_remote_package
      IMPORTING is_tadir      TYPE tadir
      RETURNING VALUE(rs_pkg) TYPE ty_pkg.
    METHODS prepare_method_maps
      IMPORTING iv_class TYPE seoclsname.
    METHODS method_include_name
      IMPORTING iv_class       TYPE seoclsname
                iv_index       TYPE i
      RETURNING VALUE(rv_incl) TYPE progname.
    METHODS is_trivial
      IMPORTING it_source      TYPE string_table
      RETURNING VALUE(rv_flag) TYPE abap_bool.
    METHODS strip_comments CHANGING ct_source TYPE string_table.
    METHODS collapse_missing_object
      IMPORTING is_tadir TYPE tadir
                iv_first TYPE i.
    METHODS add_export_object
      IMPORTING is_result TYPE ty_result
                it_rows   TYPE tt_result.
    METHODS read_remote
      IMPORTING iv_include TYPE progname
                iv_object  TYPE trobjtype
      EXPORTING et_source  TYPE string_table
                es_trdir   TYPE trdir
                ev_subrc   TYPE sysubrc
                ev_message TYPE char255
                ev_via     TYPE char3.
    METHODS normalize CHANGING ct_source TYPE string_table.
    METHODS first_difference
      IMPORTING it_a          TYPE string_table
                it_b          TYPE string_table
      RETURNING VALUE(rv_idx) TYPE i.
    METHODS summary_text RETURNING VALUE(rv_text) TYPE string.
    METHODS display.
    METHODS set_column_text
      IMPORTING io_columns TYPE REF TO cl_salv_columns_table
                iv_column  TYPE lvc_fname
                iv_text    TYPE csequence.
    METHODS show_diff IMPORTING iv_include TYPE progname.
    METHODS show_diff_popup IMPORTING is_result TYPE ty_result.
    METHODS on_link_click FOR EVENT link_click OF cl_salv_events_table
      IMPORTING row column.
    " Markdown export
    METHODS add_export
      IMPORTING is_result TYPE ty_result
                it_local  TYPE string_table
                it_remote TYPE string_table.
    METHODS compute_ops
      IMPORTING it_old        TYPE string_table
                it_new        TYPE string_table
      RETURNING VALUE(rt_ops) TYPE tt_op.
    METHODS unified_diff
      IMPORTING it_old          TYPE string_table
                it_new          TYPE string_table
                iv_old_label    TYPE string
                iv_new_label    TYPE string
      RETURNING VALUE(rt_lines) TYPE string_table.
    METHODS export_document RETURNING VALUE(rt_lines) TYPE string_table.
    METHODS write_export.
    METHODS fmt_date
      IMPORTING iv_date        TYPE d
      RETURNING VALUE(rv_text) TYPE string.
    METHODS yes_no
      IMPORTING iv_flag        TYPE abap_bool
      RETURNING VALUE(rv_text) TYPE string.
ENDCLASS.

CLASS lcl_app IMPLEMENTATION.

  METHOD constructor.
    mo_target = io_target.
  ENDMETHOD.

  METHOD run.
    DATA lt_tadir TYPE tt_tadir.

    DATA(lv_error) = mo_target->connect( ).
    IF lv_error IS NOT INITIAL.
      MESSAGE lv_error TYPE 'S' DISPLAY LIKE 'E'.
      RETURN.
    ENDIF.
    mv_remote_sid = mo_target->sysid( ).

    mv_export = xsdbool( p_dry = abap_false
                         AND ( p_xpc IS NOT INITIAL OR p_xsrv IS NOT INITIAL ) ).

    SELECT * FROM tadir
      WHERE pgmid    = 'R3TR'
        AND object   IN @s_type
        AND obj_name IN @s_name
        AND devclass IN @s_devc
        AND delflag  = @space
      ORDER BY devclass, object, obj_name
      INTO TABLE @lt_tadir.

    mv_obj_total = lines( lt_tadir ).
    IF mv_obj_total = 0.
      MESSAGE 'No objects found for this selection' TYPE 'S' DISPLAY LIKE 'W'.
      RETURN.
    ENDIF.

    " Limit the number of objects (0 = no limit)
    IF p_max > 0 AND mv_obj_total > p_max.
      DELETE lt_tadir FROM p_max + 1.
    ENDIF.
    mv_obj_used = lines( lt_tadir ).

    compare_objects( lt_tadir ).

    IF mv_export = abap_true.
      write_export( ).
    ENDIF.

    IF p_equal = abap_false AND p_dry = abap_false.
      " Rows with a package difference are always kept
      DELETE mt_result WHERE status = c_equal AND pkg_diff = abap_false.
    ENDIF.

    MESSAGE summary_text( ) TYPE 'S'.
    display( ).
  ENDMETHOD.

  METHOD compare_objects.
    IF mv_remote_sid IS INITIAL.
      mv_remote_sid = mo_target->sysid( ).
    ENDIF.

    LOOP AT it_tadir INTO DATA(ls_tadir).
      cl_progress_indicator=>progress_indicate(
        i_text               = |{ ls_tadir-object } { ls_tadir-obj_name }|
        i_processed          = sy-tabix
        i_total              = lines( it_tadir )
        i_output_immediately = abap_false ).

      " Package assignment in the target (not in a dry run)
      DATA(ls_pkg) = VALUE ty_pkg( object   = ls_tadir-object
                                   obj_name = ls_tadir-obj_name
                                   devclass = ls_tadir-devclass
                                   state    = 'U' ).
      IF p_dry = abap_false.
        ls_pkg = get_remote_package( ls_tadir ).
        IF ls_pkg-state = 'N'
        OR ( ls_pkg-state = 'F' AND ls_pkg-devclass_rem <> ls_pkg-devclass ).
          APPEND ls_pkg TO mt_pkg_diff.
        ENDIF.
      ENDIF.

      " Method include mapping by method name (A6)
      CLEAR: mt_meth_loc, mt_meth_rem, mv_meth_rem_ok.
      IF ls_tadir-object = 'CLAS' AND p_dry = abap_false.
        prepare_method_maps( CONV #( ls_tadir-obj_name ) ).
      ENDIF.

      " Object without TADIR entry in the target: buffer the export until
      " it is known whether the whole object is missing (A7)
      DATA(lv_first) = lines( mt_result ) + 1.
      CLEAR mt_pending.
      mv_buffer = xsdbool( ls_pkg-state = 'N' ).

      LOOP AT get_includes( ls_tadir ) INTO DATA(lv_include).
        " Compare includes shared by several objects only once
        INSERT lv_include INTO TABLE mt_done.
        IF sy-subrc = 0.
          compare_include( is_tadir = ls_tadir is_pkg = ls_pkg iv_include = lv_include ).
        ENDIF.
      ENDLOOP.

      IF mv_buffer = abap_true.
        collapse_missing_object( is_tadir = ls_tadir iv_first = lv_first ).
        CLEAR: mv_buffer, mt_pending.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD get_includes.
    DATA lv_main TYPE progname.
    DATA lt_incl TYPE STANDARD TABLE OF progname.

    CASE is_tadir-object.
      WHEN 'PROG'.
        lv_main = is_tadir-obj_name.

      WHEN 'CLAS'.
        " Class pool plus all section, method and local includes
        DATA(lv_class) = CONV seoclsname( is_tadir-obj_name ).
        APPEND cl_oo_classname_service=>get_classpool_name( lv_class ) TO rt_includes.
        LOOP AT cl_oo_classname_service=>get_all_class_includes( lv_class ) INTO DATA(lv_ci).
          " CS and CT are internal includes, not compared (A6)
          IF strlen( lv_ci ) = 32 AND ( lv_ci+30(2) = 'CS' OR lv_ci+30(2) = 'CT' ).
            CONTINUE.
          ENDIF.
          APPEND lv_ci TO rt_includes.
        ENDLOOP.

      WHEN 'INTF'.
        lv_main = cl_oo_classname_service=>get_interfacepool_name(
                    CONV seoclsname( is_tadir-obj_name ) ).

      WHEN 'FUGR'.
        " Z_FG -> SAPLZ_FG ; /NS/FG -> /NS/SAPLFG
        IF is_tadir-obj_name(1) = '/'.
          DATA lv_ns   TYPE string.
          DATA lv_rest TYPE string.
          FIND PCRE `^(/[^/]+/)(.+)$` IN is_tadir-obj_name SUBMATCHES lv_ns lv_rest.
          lv_main = |{ lv_ns }SAPL{ lv_rest }|.
        ELSE.
          lv_main = |SAPL{ is_tadir-obj_name }|.
        ENDIF.
    ENDCASE.

    IF lv_main IS NOT INITIAL.
      APPEND lv_main TO rt_includes.
      CALL FUNCTION 'RS_GET_ALL_INCLUDES'
        EXPORTING
          program      = lv_main
        TABLES
          includetab   = lt_incl
        EXCEPTIONS
          not_existent = 1
          no_program   = 2
          OTHERS       = 3.
      IF sy-subrc = 0.
        APPEND LINES OF lt_incl TO rt_includes.
      ENDIF.
    ENDIF.

    SORT rt_includes BY table_line.
    DELETE ADJACENT DUPLICATES FROM rt_includes COMPARING table_line.
    IF s_incl[] IS NOT INITIAL.
      DELETE rt_includes WHERE table_line NOT IN s_incl.
    ENDIF.
  ENDMETHOD.

  METHOD get_remote_package.
    " Package of the object in the target. If the read fails once (e.g.
    " no authorization), the check is switched off for the rest of the run.
    rs_pkg = VALUE #( object   = is_tadir-object
                      obj_name = is_tadir-obj_name
                      devclass = is_tadir-devclass
                      state    = 'U' ).
    IF mv_pkg_off = abap_true.
      RETURN.
    ENDIF.

    DATA(ls_info) = mo_target->read_tadir( iv_object   = is_tadir-object
                                           iv_obj_name = is_tadir-obj_name ).
    CASE ls_info-subrc.
      WHEN 0.
        rs_pkg-state        = 'F'.
        rs_pkg-devclass_rem = ls_info-devclass.
      WHEN 1.
        rs_pkg-state = 'N'.
      WHEN OTHERS.
        mv_pkg_off  = abap_true.
        mv_pkg_info = |Package check in { mv_remote_sid } switched off: { ls_info-message }|.
    ENDCASE.
  ENDMETHOD.

  METHOD method_include_name.
    " TMDIR-METHODINDX encoded in base 36 (0-9, A-Z), 3 characters,
    " e.g. 2 -> CM002, 14 -> CM00E, 40 -> CM014 (A6)
    CONSTANTS lc_digits TYPE c LENGTH 36 VALUE '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'.
    DATA lv_root TYPE c LENGTH 30.
    DATA lv_code TYPE c LENGTH 3.

    lv_root = iv_class.
    TRANSLATE lv_root USING ' ='.
    DATA(lv_n) = iv_index.
    DATA(lv_pos) = 2.
    WHILE lv_pos >= 0.
      DATA(lv_d) = lv_n MOD 36.
      lv_code+lv_pos(1) = lc_digits+lv_d(1).
      lv_n = lv_n DIV 36.
      lv_pos = lv_pos - 1.
    ENDWHILE.
    rv_incl = |{ lv_root }CM{ lv_code }|.
  ENDMETHOD.

  METHOD prepare_method_maps.
    " Local: include -> method. Target: method -> include (via TMDIR).

    cl_oo_classname_service=>get_all_method_includes(
      EXPORTING  clsname            = iv_class
      RECEIVING  result             = DATA(lt_mwi)
      EXCEPTIONS class_not_existing = 1
                 OTHERS             = 2 ).
    IF sy-subrc <> 0.
      RETURN.
    ENDIF.
    LOOP AT lt_mwi INTO DATA(ls_mwi).
      INSERT VALUE #( incname = ls_mwi-incname cpdname = ls_mwi-cpdkey-cpdname ) INTO TABLE mt_meth_loc.
    ENDLOOP.

    IF mv_meth_off = abap_true.
      RETURN.
    ENDIF.

    " Self-check of the include name encoding against the local system
    SELECT methodindx, methodname FROM tmdir
      WHERE classname = @iv_class AND methodindx <> 0
      INTO TABLE @DATA(lt_tmdir_loc).
    LOOP AT lt_tmdir_loc INTO DATA(ls_tl).
      READ TABLE mt_meth_loc WITH KEY incname = method_include_name( iv_class = iv_class
                                                                     iv_index = CONV #( ls_tl-methodindx ) )
           TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        mv_meth_off  = abap_true.
        mv_meth_info = |Method mapping switched off: include name check failed for { iv_class }|.
        RETURN.
      ENDIF.
    ENDLOOP.

    " Target TMDIR
    mo_target->read_tmdir( EXPORTING iv_class = iv_class
                           IMPORTING et_tmdir = DATA(lt_tmdir)
                                     ev_error = DATA(lv_error) ).
    IF lv_error IS NOT INITIAL.
      mv_meth_off  = abap_true.
      mv_meth_info = |Method mapping switched off: { lv_error }|.
      RETURN.
    ENDIF.
    LOOP AT lt_tmdir INTO DATA(ls_tm) WHERE methodindx <> 0 AND methodname IS NOT INITIAL.
      INSERT VALUE #( cpdname = ls_tm-methodname
                      incname = method_include_name( iv_class = iv_class
                                                     iv_index = ls_tm-methodindx ) )
             INTO TABLE mt_meth_rem.
    ENDLOOP.
    mv_meth_rem_ok = abap_true.
  ENDMETHOD.

  METHOD is_trivial.
    " Only blank lines and comments
    rv_flag = abap_true.
    LOOP AT it_source INTO DATA(lv_line).
      DATA(lv_trim) = condense( lv_line ).
      IF lv_trim IS INITIAL.
        CONTINUE.
      ENDIF.
      IF ( strlen( lv_line ) > 0 AND lv_line(1) = '*' ) OR lv_trim(1) = '"'.
        CONTINUE.
      ENDIF.
      rv_flag = abap_false.
      RETURN.
    ENDLOOP.
  ENDMETHOD.

  METHOD strip_comments.
    " Remove full-line comments and the blank lines left behind
    LOOP AT ct_source ASSIGNING FIELD-SYMBOL(<l>).
      DATA(lv_trim) = condense( <l> ).
      IF lv_trim IS INITIAL
      OR ( strlen( <l> ) > 0 AND <l>(1) = '*' )
      OR lv_trim(1) = '"'.
        DELETE ct_source.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD collapse_missing_object.
    " Object without TADIR entry in the target (A7). If none of its
    " includes exists there, report one row for the object instead of
    " one row per include. Otherwise keep the include rows and write the
    " buffered export sections.
    DATA lt_rows TYPE tt_result.
    DATA ls_obj  TYPE ty_result.

    IF lines( mt_result ) < iv_first.
      RETURN.
    ENDIF.

    LOOP AT mt_result INTO DATA(ls_r) FROM iv_first.
      IF ls_r-status <> c_missing AND ls_r-status <> c_empty.
        IF mv_export = abap_true.
          LOOP AT mt_pending INTO DATA(ls_p).
            READ TABLE mt_result INTO DATA(ls_x) WITH KEY include = ls_p-include.
            IF sy-subrc = 0.
              add_export( is_result = ls_x it_local = ls_p-local it_remote = ls_p-remote ).
            ENDIF.
          ENDLOOP.
        ENDIF.
        RETURN.
      ENDIF.
      APPEND ls_r TO lt_rows.
    ENDLOOP.

    DELETE mt_result FROM iv_first.

    ls_obj = VALUE #( icon     = icon_yellow_light
                      status   = c_obj_miss
                      devclass = is_tadir-devclass
                      pkg_diff = abap_true
                      object   = is_tadir-object
                      obj_name = is_tadir-obj_name
                      include  = is_tadir-obj_name
                      via      = lt_rows[ 1 ]-via ).
    LOOP AT lt_rows INTO ls_r.
      ls_obj-lines_loc = ls_obj-lines_loc + ls_r-lines_loc.
      IF ls_r-udat_loc > ls_obj-udat_loc.
        ls_obj-udat_loc = ls_r-udat_loc.
        ls_obj-unam_loc = ls_r-unam_loc.
      ENDIF.
    ENDLOOP.
    ls_obj-message = |No TADIR entry in { mv_remote_sid }; none of { lines( lt_rows ) } includes exists there|.
    APPEND ls_obj TO mt_result.

    IF mv_export = abap_true.
      add_export_object( is_result = ls_obj it_rows = lt_rows ).
    ENDIF.
  ENDMETHOD.

  METHOD add_export_object.
    mv_export_no = mv_export_no + 1.
    APPEND |### { mv_export_no }. { is_result-object } `{ is_result-obj_name }` - { c_obj_miss }| TO mt_export.
    APPEND `` TO mt_export.
    APPEND |- Package `{ is_result-devclass }` in { sy-sysid }; no TADIR entry in { mv_remote_sid }, |
        && |none of its { lines( it_rows ) } includes exists there| TO mt_export.
    APPEND |- Last change in { sy-sysid }: { is_result-unam_loc } on { fmt_date( is_result-udat_loc ) }; |
        && |{ is_result-lines_loc } lines in total (after normalization)| TO mt_export.
    APPEND `` TO mt_export.
    APPEND |\| Include \| Lines \| Changed \| Content \|| TO mt_export.
    APPEND `|---|---:|---|---|` TO mt_export.
    LOOP AT it_rows INTO DATA(ls_r).
      APPEND |\| `{ ls_r-include }` \| { ls_r-lines_loc } \| { ls_r-unam_loc } { fmt_date( ls_r-udat_loc ) } \| |
          && COND string( WHEN ls_r-status = c_empty THEN `comments only`
                          WHEN ls_r-method IS NOT INITIAL THEN |method `{ ls_r-method }`|
                          ELSE `code` ) && | \||
          TO mt_export.
    ENDLOOP.
    APPEND `` TO mt_export.

    IF p_xmsrc = abap_false.
      APPEND |Source not included (option "Export source of missing objects" not set).| TO mt_export.
      APPEND `` TO mt_export.
      RETURN.
    ENDIF.
    LOOP AT mt_pending INTO DATA(ls_p).
      APPEND |Source of `{ ls_p-include }` in { sy-sysid }| &&
             COND string( WHEN p_xmax > 0 AND lines( ls_p-local ) > p_xmax
                          THEN | (first { p_xmax } of { lines( ls_p-local ) } lines)| ) && `:` TO mt_export.
      APPEND `` TO mt_export.
      APPEND '````abap' TO mt_export.
      LOOP AT ls_p-local INTO DATA(lv_line).
        IF p_xmax > 0 AND sy-tabix > p_xmax.
          EXIT.
        ENDIF.
        APPEND lv_line TO mt_export.
      ENDLOOP.
      APPEND '````' TO mt_export.
      APPEND `` TO mt_export.
    ENDLOOP.
  ENDMETHOD.

  METHOD compare_include.
    DATA lt_local        TYPE string_table.
    DATA lt_remote       TYPE string_table.
    DATA ls_trdir_remote TYPE trdir.
    DATA lv_subrc        TYPE sysubrc.
    DATA lv_meth_missing TYPE abap_bool.
    DATA lt_local_nc     TYPE string_table.
    DATA lt_remote_nc    TYPE string_table.

    " Only includes that exist locally in an active version
    SELECT SINGLE unam, udat FROM trdir
      WHERE name = @iv_include
      INTO @DATA(ls_trdir_local).
    IF sy-subrc <> 0.
      RETURN.
    ENDIF.
    mv_incl_count = mv_incl_count + 1.

    APPEND INITIAL LINE TO mt_result ASSIGNING FIELD-SYMBOL(<r>).
    <r>-devclass = is_tadir-devclass.
    <r>-object   = is_tadir-object.
    <r>-obj_name = is_tadir-obj_name.
    <r>-include  = iv_include.
    <r>-unam_loc = ls_trdir_local-unam.
    <r>-udat_loc = ls_trdir_local-udat.
    <r>-devclass_rem = is_pkg-devclass_rem.
    <r>-pkg_diff = xsdbool( is_pkg-state = 'N'
                            OR ( is_pkg-state = 'F' AND is_pkg-devclass_rem <> is_pkg-devclass ) ).

    READ REPORT iv_include INTO lt_local STATE 'A'.
    IF sy-subrc <> 0.
      <r>-icon    = icon_message_error.
      <r>-status  = c_error.
      <r>-message = 'Local source code not readable'.
      RETURN.
    ENDIF.
    DATA(lt_local_raw) = lt_local.

    normalize( CHANGING ct_source = lt_local ).
    <r>-lines_loc = lines( lt_local ).

    " Dry run: no remote access
    IF p_dry = abap_true.
      <r>-icon   = icon_light_out.
      <r>-status = c_planned.
      RETURN.
    ENDIF.

    " Method includes: match by method name (A6)
    DATA(lv_inc_rem) = iv_include.
    READ TABLE mt_meth_loc INTO DATA(ls_ml) WITH TABLE KEY incname = iv_include.
    IF sy-subrc = 0.
      <r>-method = ls_ml-cpdname.
      IF mv_meth_rem_ok = abap_true.
        READ TABLE mt_meth_rem INTO DATA(ls_mr) WITH TABLE KEY cpdname = ls_ml-cpdname.
        IF sy-subrc = 0.
          lv_inc_rem = ls_mr-incname.
        ELSE.
          lv_meth_missing = abap_true.
        ENDIF.
      ENDIF.
    ENDIF.
    IF lv_inc_rem <> iv_include.
      <r>-include_rem = lv_inc_rem.
    ENDIF.

    IF lv_meth_missing = abap_true.
      lv_subrc = 1.
      <r>-via     = 'RPY'.
      <r>-message = |Method { ls_ml-cpdname } not in { mv_remote_sid }|.
    ELSE.
      read_remote( EXPORTING iv_include = lv_inc_rem
                             iv_object  = is_tadir-object
                   IMPORTING et_source  = lt_remote
                             es_trdir   = ls_trdir_remote
                             ev_subrc   = lv_subrc
                             ev_message = <r>-message
                             ev_via     = <r>-via ).
    ENDIF.

    IF <r>-pkg_diff = abap_true.
      DATA(lv_pkg_note) = COND string(
        WHEN is_pkg-state = 'N' THEN |No TADIR entry in { mv_remote_sid }|
        ELSE |Package in { mv_remote_sid }: { is_pkg-devclass_rem }| ).
      <r>-message = COND #( WHEN <r>-message IS INITIAL THEN lv_pkg_note
                            ELSE |{ lv_pkg_note }; { <r>-message }| ).
    ENDIF.
    CASE lv_subrc.
      WHEN 0.
      WHEN 1.
        IF is_trivial( lt_local_raw ) = abap_true.
          " Only comments/blank lines locally - not a real difference (A6)
          <r>-icon   = icon_led_inactive.
          <r>-status = c_empty.
          RETURN.
        ENDIF.
        <r>-icon   = icon_yellow_light.
        <r>-status = c_missing.
        IF mv_buffer = abap_true.
          APPEND VALUE #( include = iv_include local = lt_local_raw ) TO mt_pending.
        ELSEIF mv_export = abap_true.
          add_export( is_result = <r> it_local = lt_local_raw it_remote = VALUE #( ) ).
        ENDIF.
        RETURN.
      WHEN OTHERS.
        <r>-icon   = icon_message_error.
        <r>-status = c_error.
        RETURN.
    ENDCASE.
    DATA(lt_remote_raw) = lt_remote.

    <r>-unam_rem = ls_trdir_remote-unam.
    <r>-udat_rem = ls_trdir_remote-udat.

    normalize( CHANGING ct_source = lt_remote ).
    <r>-lines_rem = lines( lt_remote ).

    IF lt_local = lt_remote.
      <r>-icon   = icon_green_light.
      <r>-status = c_equal.
    ELSE.
      <r>-icon       = icon_red_light.
      <r>-status     = c_diff.
      <r>-first_diff = first_difference( it_a = lt_local it_b = lt_remote ).
      " Only comment lines differ? (A7)
      IF p_comm = abap_false.
        lt_local_nc  = lt_local.
        lt_remote_nc = lt_remote.
        strip_comments( CHANGING ct_source = lt_local_nc ).
        strip_comments( CHANGING ct_source = lt_remote_nc ).
        IF lt_local_nc = lt_remote_nc.
          <r>-icon   = icon_led_yellow.
          <r>-status = c_diff_comm.
        ENDIF.
      ENDIF.
      IF mv_buffer = abap_true.
        APPEND VALUE #( include = iv_include local = lt_local_raw remote = lt_remote_raw ) TO mt_pending.
      ELSEIF mv_export = abap_true.
        add_export( is_result = <r> it_local = lt_local_raw it_remote = lt_remote_raw ).
      ENDIF.
    ENDIF.
  ENDMETHOD.

  METHOD read_remote.
    " The target is read by include name only - its package is not used.
    DATA(ls_read) = mo_target->read_include( iv_include = iv_include
                                             iv_object  = iv_object ).
    et_source  = ls_read-source.
    es_trdir   = VALUE #( name = iv_include unam = ls_read-unam udat = ls_read-udat ).
    ev_subrc   = ls_read-subrc.
    ev_message = ls_read-message.
    ev_via     = ls_read-via.
  ENDMETHOD.

  METHOD normalize.
    LOOP AT ct_source ASSIGNING FIELD-SYMBOL(<l>).
      IF p_trail = abap_true.
        <l> = replace( val = <l> pcre = `\s+$` with = `` ).
      ENDIF.
      IF p_case = abap_true.
        TRANSLATE <l> TO UPPER CASE.
      ENDIF.
      DATA(lv_trim) = condense( <l> ).
      IF ( p_blank = abap_true AND lv_trim IS INITIAL )
      OR ( p_comm  = abap_true AND ( strlen( <l> ) > 0 AND <l>(1) = '*' ) )
      OR ( p_comm  = abap_true AND ( strlen( lv_trim ) > 0 AND lv_trim(1) = '"' ) ).
        DELETE ct_source.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD first_difference.
    DATA(lv_max) = nmax( val1 = lines( it_a ) val2 = lines( it_b ) ).
    DO lv_max TIMES.
      IF VALUE #( it_a[ sy-index ] OPTIONAL ) <> VALUE #( it_b[ sy-index ] OPTIONAL ).
        rv_idx = sy-index. " line number in the normalized text
        RETURN.
      ENDIF.
    ENDDO.
  ENDMETHOD.

  METHOD summary_text.
    DATA(lv_limit) = COND string(
      WHEN mv_obj_used < mv_obj_total
      THEN | (limited to { p_max } of { mv_obj_total } objects)| ).

    IF p_dry = abap_true.
      DATA(lv_lines) = REDUCE i( INIT n = 0 FOR r IN mt_result NEXT n = n + r-lines_loc ).
      rv_text = |Dry run: { mv_obj_used } objects, { mv_incl_count } includes, |
             && |{ lv_lines } lines would be compared{ lv_limit }|.
    ELSE.
      rv_text = |{ mv_obj_used } objects, { mv_incl_count } includes compared{ lv_limit }|.
    ENDIF.
    IF p_dry = abap_false AND mv_pkg_off = abap_false.
      rv_text = |{ rv_text }, { lines( mt_pkg_diff ) } package differences|.
    ENDIF.
    IF mv_pkg_info IS NOT INITIAL.
      rv_text = |{ rv_text }. { mv_pkg_info }|.
    ENDIF.
    IF mv_meth_info IS NOT INITIAL.
      rv_text = |{ rv_text }. { mv_meth_info }|.
    ENDIF.
    IF mv_export_info IS NOT INITIAL.
      rv_text = |{ rv_text }. { mv_export_info }|.
    ENDIF.
  ENDMETHOD.

  METHOD display.
    TRY.
        cl_salv_table=>factory( IMPORTING r_salv_table = DATA(lo_alv)
                                CHANGING  t_table      = mt_result ).
      CATCH cx_salv_msg INTO DATA(lx).
        MESSAGE lx TYPE 'E'.
    ENDTRY.

    lo_alv->get_functions( )->set_all( abap_true ).
    DATA(lo_cols) = lo_alv->get_columns( ).
    lo_cols->set_optimize( abap_true ).

    DATA(lv_header) = COND string(
      WHEN p_dry = abap_true
      THEN |Source compare (DRY RUN) { sy-sysid } <-> { mv_remote_sid } ({ p_dest })|
      ELSE |Source compare { sy-sysid } <-> { mv_remote_sid } ({ p_dest })| ).
    lo_alv->get_display_settings( )->set_list_header( CONV #( lv_header ) ).

    set_column_text( io_columns = lo_cols iv_column = 'ICON'       iv_text = 'Status' ).
    set_column_text( io_columns = lo_cols iv_column = 'STATUS'     iv_text = 'Result' ).
    set_column_text( io_columns = lo_cols iv_column = 'INCLUDE'    iv_text = 'Include' ).
    set_column_text( io_columns = lo_cols iv_column = 'DEVCLASS'   iv_text = |Package { sy-sysid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'DEVCLASS_REM' iv_text = |Package { mv_remote_sid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'PKG_DIFF'   iv_text = 'Pkg differs' ).
    set_column_text( io_columns = lo_cols iv_column = 'LINES_LOC'  iv_text = |Lines { sy-sysid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'LINES_REM'  iv_text = |Lines { mv_remote_sid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'FIRST_DIFF' iv_text = '1st diff line' ).
    set_column_text( io_columns = lo_cols iv_column = 'UNAM_LOC'   iv_text = |Changed by { sy-sysid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'UDAT_LOC'   iv_text = |Changed on { sy-sysid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'UNAM_REM'   iv_text = |Changed by { mv_remote_sid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'UDAT_REM'   iv_text = |Changed on { mv_remote_sid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'MESSAGE'    iv_text = 'Message' ).
    set_column_text( io_columns = lo_cols iv_column = 'VIA'        iv_text = 'Read via' ).
    set_column_text( io_columns = lo_cols iv_column = 'METHOD'     iv_text = 'Method' ).
    set_column_text( io_columns = lo_cols iv_column = 'INCLUDE_REM' iv_text = |Include { mv_remote_sid }| ).

    TRY.
        IF p_dry = abap_true.
          " Nothing remote to show in a dry run
          lo_cols->get_column( 'LINES_REM' )->set_visible( abap_false ).
          lo_cols->get_column( 'FIRST_DIFF' )->set_visible( abap_false ).
          lo_cols->get_column( 'UNAM_REM' )->set_visible( abap_false ).
          lo_cols->get_column( 'UDAT_REM' )->set_visible( abap_false ).
          lo_cols->get_column( 'DEVCLASS_REM' )->set_visible( abap_false ).
          lo_cols->get_column( 'PKG_DIFF' )->set_visible( abap_false ).
          lo_cols->get_column( 'VIA' )->set_visible( abap_false ).
          lo_cols->get_column( 'INCLUDE_REM' )->set_visible( abap_false ).
        ELSE.
          CAST cl_salv_column_table( lo_cols->get_column( 'PKG_DIFF' )
            )->set_cell_type( if_salv_c_cell_type=>checkbox ).
          CAST cl_salv_column_table( lo_cols->get_column( 'INCLUDE' )
            )->set_cell_type( if_salv_c_cell_type=>hotspot ).
        ENDIF.
      CATCH cx_salv_not_found.
    ENDTRY.

    SET HANDLER on_link_click FOR lo_alv->get_event( ).
    lo_alv->display( ).
  ENDMETHOD.

  METHOD set_column_text.
    " Set short, medium and long text, otherwise ALV may show DDIC texts
    TRY.
        DATA(lo_col) = io_columns->get_column( iv_column ).
        lo_col->set_short_text( CONV #( iv_text ) ).
        lo_col->set_medium_text( CONV #( iv_text ) ).
        lo_col->set_long_text( CONV #( iv_text ) ).
      CATCH cx_salv_not_found.
    ENDTRY.
  ENDMETHOD.

  METHOD on_link_click.
    READ TABLE mt_result INTO DATA(ls_r) INDEX row.
    IF sy-subrc = 0 AND column = 'INCLUDE' AND p_dry = abap_false AND ls_r-status <> c_obj_miss.
      IF ls_r-via = 'RPY'.
        " RSVRSRS3 cannot read class/interface includes as REPS (A5)
        show_diff_popup( ls_r ).
      ELSE.
        show_diff( ls_r-include ).
      ENDIF.
    ENDIF.
  ENDMETHOD.

  METHOD show_diff_popup.
    TYPES: BEGIN OF ty_txt,
             line TYPE c LENGTH 255,
           END OF ty_txt.
    DATA lt_local TYPE string_table.
    DATA lt_txt   TYPE STANDARD TABLE OF ty_txt WITH EMPTY KEY.

    READ REPORT is_result-include INTO lt_local STATE 'A'.
    DATA(lv_inc_rem) = COND progname( WHEN is_result-include_rem IS NOT INITIAL
                                      THEN is_result-include_rem ELSE is_result-include ).
    read_remote( EXPORTING iv_include = lv_inc_rem
                           iv_object  = is_result-object
                 IMPORTING et_source  = DATA(lt_remote)
                           ev_subrc   = DATA(lv_subrc)
                           ev_message = DATA(lv_message) ).
    IF lv_subrc = 1.
      MESSAGE |{ is_result-include } does not exist in { mv_remote_sid }| TYPE 'S'.
      RETURN.
    ELSEIF lv_subrc <> 0.
      MESSAGE lv_message TYPE 'S' DISPLAY LIKE 'E'.
      RETURN.
    ENDIF.

    lt_txt = VALUE #( FOR lv_l IN unified_diff( it_old       = lt_remote
                                                 it_new       = lt_local
                                                 iv_old_label = |{ mv_remote_sid }/{ lv_inc_rem }|
                                                 iv_new_label = |{ sy-sysid }/{ is_result-include }| )
                      ( line = lv_l ) ).
    TRY.
        cl_salv_table=>factory( IMPORTING r_salv_table = DATA(lo_pop)
                                CHANGING  t_table      = lt_txt ).
        lo_pop->set_screen_popup( start_column = 5  end_column = 200
                                  start_line   = 3  end_line   = 35 ).
        lo_pop->get_display_settings( )->set_list_header(
          CONV #( |Raw diff { mv_remote_sid } (-) vs. { sy-sysid } (+): { is_result-include }| ) ).
        lo_pop->get_columns( )->set_optimize( abap_true ).
        lo_pop->display( ).
      CATCH cx_salv_msg.
        MESSAGE 'Diff display failed' TYPE 'S' DISPLAY LIKE 'E'.
    ENDTRY.
  ENDMETHOD.

  METHOD show_diff.
    " (A3) VERIFIED in RSVRSRS3 (PARAMETERS block at program start):
    "      OBJNAME, OBJNAM2, OBJTYP1, OBJTYP2, VERSNO1, VERSNO2,
    "      INFOLN1A/B, INFOLN2A/B, LOG_DST1, LOG_DEST, REM_SYS1, REM_SYST.
    "      Only LOG_DST1 set -> REMOTE_COMP = TRUE, SORT_VERS = FALSE:
    "      left = side 2 (local), right = side 1 (LOG_DST1 = target).
    "      REM_SYS1 is used for display only (REMSYST_RGT).
    DATA(lt_params) = VALUE rsparams_tt(
      kind = 'P' sign = 'I' option = 'EQ'
      ( selname = 'OBJNAME'  low = iv_include )
      ( selname = 'OBJNAM2'  low = iv_include )
      ( selname = 'OBJTYP1'  low = 'REPS' )
      ( selname = 'OBJTYP2'  low = 'REPS' )
      ( selname = 'VERSNO1'  low = '00000' )
      ( selname = 'VERSNO2'  low = '00000' )
      ( selname = 'LOG_DST1' low = p_dest )
      ( selname = 'REM_SYS1' low = mv_remote_sid ) ).

    SUBMIT rsvrsrs3 WITH SELECTION-TABLE lt_params AND RETURN.
  ENDMETHOD.

*----------------------------------------------------------------------*
* Markdown export
*----------------------------------------------------------------------*
  METHOD add_export.
    " One detail section per include that differs or is missing.
    " Diffs always use the RAW source (normalization only drives the status).
    mv_export_no = mv_export_no + 1.

    APPEND |### { mv_export_no }. `{ is_result-include }` - { is_result-status }| TO mt_export.
    APPEND `` TO mt_export.
    APPEND |- Object: { is_result-object } `{ is_result-obj_name }`, package `{ is_result-devclass }`|
        && COND string( WHEN is_result-pkg_diff = abap_true AND is_result-devclass_rem IS INITIAL
                          THEN | (no TADIR entry in { mv_remote_sid })|
                        WHEN is_result-pkg_diff = abap_true
                          THEN | (in { mv_remote_sid }: `{ is_result-devclass_rem }`)| ) TO mt_export.
    IF is_result-method IS NOT INITIAL.
      APPEND |- Method: `{ is_result-method }`|
          && COND string( WHEN is_result-include_rem IS NOT INITIAL
                          THEN |; include in { mv_remote_sid }: `{ is_result-include_rem }`| ) TO mt_export.
    ENDIF.
    APPEND |- { sy-sysid } (local): changed by { is_result-unam_loc } on { fmt_date( is_result-udat_loc ) }, |
        && |{ lines( it_local ) } lines; target read via { is_result-via }| TO mt_export.

    IF is_result-status = c_missing.
      APPEND |- { mv_remote_sid } (target): { COND string( WHEN is_result-message IS NOT INITIAL
                                                         THEN is_result-message ELSE `include not found` ) }| TO mt_export.
      APPEND `` TO mt_export.
      APPEND |Local source in { sy-sysid }| &&
             COND string( WHEN p_xmax > 0 AND lines( it_local ) > p_xmax
                          THEN | (first { p_xmax } of { lines( it_local ) } lines)| ) && `:` TO mt_export.
      APPEND `` TO mt_export.
      APPEND '````abap' TO mt_export.
      LOOP AT it_local INTO DATA(lv_line).
        IF p_xmax > 0 AND sy-tabix > p_xmax.
          EXIT.
        ENDIF.
        APPEND lv_line TO mt_export.
      ENDLOOP.
      APPEND '````' TO mt_export.
    ELSE.
      APPEND |- { mv_remote_sid } (target): changed by { is_result-unam_rem } on { fmt_date( is_result-udat_rem ) }, |
          && |{ lines( it_remote ) } lines| TO mt_export.
      APPEND |- First difference after normalization: line { is_result-first_diff }| TO mt_export.
      APPEND `` TO mt_export.
      APPEND '````diff' TO mt_export.
      APPEND LINES OF unified_diff( it_old       = it_remote
                                    it_new       = it_local
                                    iv_old_label = |{ mv_remote_sid }/{ COND progname( WHEN is_result-include_rem IS NOT INITIAL
                                                                                   THEN is_result-include_rem
                                                                                   ELSE is_result-include ) }|
                                    iv_new_label = |{ sy-sysid }/{ is_result-include }| ) TO mt_export.
      APPEND '````' TO mt_export.
    ENDIF.
    APPEND `` TO mt_export.
  ENDMETHOD.

  METHOD compute_ops.
    " Line alignment from SVRS_COMPUTE_DELTA_REPS, the same delta that
    " RSVRSRS3 displays. Semantics see header (A4).
    " old = target (remote), new = local.
    DATA lt_old   TYPE STANDARD TABLE OF abaptxt255 WITH EMPTY KEY.
    DATA lt_new   TYPE STANDARD TABLE OF abaptxt255 WITH EMPTY KEY.
    DATA lt_delta TYPE STANDARD TABLE OF vxabapt255 WITH EMPTY KEY.
    DATA lt_tro   TYPE STANDARD TABLE OF trdir WITH EMPTY KEY.
    DATA lt_trn   TYPE STANDARD TABLE OF trdir WITH EMPTY KEY.
    DATA lt_trd   TYPE STANDARD TABLE OF xtrdir WITH EMPTY KEY.

    lt_old = VALUE #( FOR lv_o IN it_old ( line = lv_o ) ).
    lt_new = VALUE #( FOR lv_n IN it_new ( line = lv_n ) ).

    CALL FUNCTION 'SVRS_COMPUTE_DELTA_REPS'
      EXPORTING
        compare_mode            = 1      " exact comparison (raw text)
        ignore_case_differences = space
      TABLES
        texttab_old             = lt_old
        texttab_new             = lt_new
        trdirtab_old            = lt_tro
        trdirtab_new            = lt_trn
        trdir_delta             = lt_trd
        text_delta              = lt_delta.

    DATA(lv_left)  = 1.
    DATA(lv_right) = 1.
    DATA(lv_n_old) = lines( it_old ).
    DATA(lv_n_new) = lines( it_new ).

    LOOP AT lt_delta INTO DATA(ls_d).
      " Equal lines up to the old line the delta entry refers to
      WHILE lv_left < ls_d-number AND lv_left <= lv_n_old AND lv_right <= lv_n_new.
        APPEND VALUE #( kind = ' ' old_no = lv_left new_no = lv_right
                        text = it_old[ lv_left ] ) TO rt_ops.
        lv_left  = lv_left + 1.
        lv_right = lv_right + 1.
      ENDWHILE.

      CASE ls_d-vrsflag(1).
        WHEN 'I'.
          APPEND VALUE #( kind = '+' new_no = lv_right old_pos = lv_left - 1
                          text = VALUE #( it_new[ lv_right ] OPTIONAL ) ) TO rt_ops.
          lv_right = lv_right + 1.
        WHEN 'D'.
          APPEND VALUE #( kind = '-' old_no = lv_left new_pos = lv_right - 1
                          text = VALUE #( it_old[ lv_left ] OPTIONAL ) ) TO rt_ops.
          lv_left = lv_left + 1.
        WHEN 'U'.
          APPEND VALUE #( kind = '-' old_no = lv_left new_pos = lv_right - 1
                          text = VALUE #( it_old[ lv_left ] OPTIONAL ) ) TO rt_ops.
          APPEND VALUE #( kind = '+' new_no = lv_right old_pos = lv_left
                          text = VALUE #( it_new[ lv_right ] OPTIONAL ) ) TO rt_ops.
          lv_left  = lv_left + 1.
          lv_right = lv_right + 1.
      ENDCASE.
    ENDLOOP.

    " Remaining lines after the last delta entry
    WHILE lv_left <= lv_n_old OR lv_right <= lv_n_new.
      IF lv_left <= lv_n_old AND lv_right <= lv_n_new.
        APPEND VALUE #( kind = ' ' old_no = lv_left new_no = lv_right
                        text = it_old[ lv_left ] ) TO rt_ops.
        lv_left  = lv_left + 1.
        lv_right = lv_right + 1.
      ELSEIF lv_left <= lv_n_old.
        APPEND VALUE #( kind = '-' old_no = lv_left new_pos = lv_right - 1
                        text = it_old[ lv_left ] ) TO rt_ops.
        lv_left = lv_left + 1.
      ELSE.
        APPEND VALUE #( kind = '+' new_no = lv_right old_pos = lv_left - 1
                        text = it_new[ lv_right ] ) TO rt_ops.
        lv_right = lv_right + 1.
      ENDIF.
    ENDWHILE.
  ENDMETHOD.

  METHOD unified_diff.
    DATA lt_changed TYPE STANDARD TABLE OF i WITH EMPTY KEY.
    DATA lt_hunks   TYPE tt_hunk.
    DATA lv_start   TYPE i.
    DATA lv_end     TYPE i.
    DATA lv_body    TYPE i.
    DATA lv_trunc   TYPE abap_bool.

    DATA(lt_ops) = compute_ops( it_old = it_old it_new = it_new ).
    DATA(lv_n) = lines( lt_ops ).

    " Consistency check: every old and every new line must appear once
    DATA(lv_cnt_old) = REDUCE i( INIT c = 0 FOR o IN lt_ops WHERE ( kind <> '+' ) NEXT c = c + 1 ).
    DATA(lv_cnt_new) = REDUCE i( INIT c = 0 FOR o IN lt_ops WHERE ( kind <> '-' ) NEXT c = c + 1 ).
    IF lv_cnt_old <> lines( it_old ) OR lv_cnt_new <> lines( it_new ).
      rt_lines = VALUE #( ( |! Diff alignment check failed ({ lv_cnt_old }/{ lines( it_old ) } old, |
                            && |{ lv_cnt_new }/{ lines( it_new ) } new lines) - diff omitted| ) ).
      RETURN.
    ENDIF.

    LOOP AT lt_ops TRANSPORTING NO FIELDS WHERE kind <> ' '.
      APPEND sy-tabix TO lt_changed.
    ENDLOOP.
    IF lt_changed IS INITIAL.
      rt_lines = VALUE #( ( `! No differences in the raw text` ) ).
      RETURN.
    ENDIF.

    " Group changes into hunks with p_ctx context lines
    LOOP AT lt_changed INTO DATA(lv_idx).
      DATA(lv_s) = nmax( val1 = 1    val2 = lv_idx - p_ctx ).
      DATA(lv_e) = nmin( val1 = lv_n val2 = lv_idx + p_ctx ).
      IF lv_start = 0.
        lv_start = lv_s.
        lv_end   = lv_e.
      ELSEIF lv_s <= lv_end + 1.
        lv_end = nmax( val1 = lv_end val2 = lv_e ).
      ELSE.
        APPEND VALUE #( from = lv_start to = lv_end ) TO lt_hunks.
        lv_start = lv_s.
        lv_end   = lv_e.
      ENDIF.
    ENDLOOP.
    APPEND VALUE #( from = lv_start to = lv_end ) TO lt_hunks.

    APPEND |--- { iv_old_label }| TO rt_lines.
    APPEND |+++ { iv_new_label }| TO rt_lines.

    LOOP AT lt_hunks INTO DATA(ls_hunk).
      DATA(lv_old_start) = 0.
      DATA(lv_old_cnt)   = 0.
      DATA(lv_new_start) = 0.
      DATA(lv_new_cnt)   = 0.
      LOOP AT lt_ops INTO DATA(ls_op) FROM ls_hunk-from TO ls_hunk-to.
        IF ls_op-kind <> '+'.
          lv_old_cnt = lv_old_cnt + 1.
          IF lv_old_start = 0.
            lv_old_start = ls_op-old_no.
          ENDIF.
        ENDIF.
        IF ls_op-kind <> '-'.
          lv_new_cnt = lv_new_cnt + 1.
          IF lv_new_start = 0.
            lv_new_start = ls_op-new_no.
          ENDIF.
        ENDIF.
      ENDLOOP.
      DATA(ls_first) = lt_ops[ ls_hunk-from ].
      IF lv_old_cnt = 0.
        lv_old_start = ls_first-old_pos.
      ENDIF.
      IF lv_new_cnt = 0.
        lv_new_start = ls_first-new_pos.
      ENDIF.

      APPEND |@@ -{ lv_old_start },{ lv_old_cnt } +{ lv_new_start },{ lv_new_cnt } @@| TO rt_lines.

      LOOP AT lt_ops INTO ls_op FROM ls_hunk-from TO ls_hunk-to.
        IF p_xmax > 0 AND lv_body >= p_xmax.
          lv_trunc = abap_true.
          EXIT.
        ENDIF.
        " A type c blank is lost in string templates, so map explicitly
        DATA(lv_prefix) = COND string( WHEN ls_op-kind = '-' THEN `-`
                                       WHEN ls_op-kind = '+' THEN `+`
                                       ELSE ` ` ).
        APPEND |{ lv_prefix }{ ls_op-text }| TO rt_lines.
        lv_body = lv_body + 1.
      ENDLOOP.
      IF lv_trunc = abap_true.
        EXIT.
      ENDIF.
    ENDLOOP.

    IF lv_trunc = abap_true.
      APPEND |\\ Truncated after { p_xmax } diff lines ({ lines( lt_changed ) } changed lines in total)| TO rt_lines.
    ENDIF.
  ENDMETHOD.

  METHOD export_document.
    DATA(lv_equal)   = REDUCE i( INIT c = 0 FOR r IN mt_result WHERE ( status = c_equal )   NEXT c = c + 1 ).
    DATA(lv_diff)    = REDUCE i( INIT c = 0 FOR r IN mt_result WHERE ( status = c_diff )    NEXT c = c + 1 ).
    DATA(lv_missing) = REDUCE i( INIT c = 0 FOR r IN mt_result WHERE ( status = c_missing ) NEXT c = c + 1 ).
    DATA(lv_error)   = REDUCE i( INIT c = 0 FOR r IN mt_result WHERE ( status = c_error )   NEXT c = c + 1 ).
    DATA(lv_empty)   = REDUCE i( INIT c = 0 FOR r IN mt_result WHERE ( status = c_empty )   NEXT c = c + 1 ).
    DATA(lv_comm)    = REDUCE i( INIT c = 0 FOR r IN mt_result WHERE ( status = c_diff_comm ) NEXT c = c + 1 ).
    DATA(lv_objmiss) = REDUCE i( INIT c = 0 FOR r IN mt_result WHERE ( status = c_obj_miss ) NEXT c = c + 1 ).

    DATA(lv_packages) = REDUCE string( INIT s = `` FOR p IN s_devc[]
      NEXT s = s && COND string( WHEN s IS NOT INITIAL THEN `, ` )
                 && |{ p-sign } { p-option } { p-low }|
                 && COND string( WHEN p-high IS NOT INITIAL THEN | - { p-high }| ) ).
    DATA(lv_types) = REDUCE string( INIT s = `` FOR t IN s_type[]
      NEXT s = s && COND string( WHEN s IS NOT INITIAL THEN `, ` ) && |{ t-low }| ).

    APPEND |# Source compare { sy-sysid } vs. { mv_remote_sid }| TO rt_lines.
    APPEND `` TO rt_lines.
    APPEND |- Generated: { sy-datum DATE = ISO } { sy-uzeit TIME = ISO } by { sy-uname } (report { sy-repid })| TO rt_lines.
    APPEND |- Local system: { sy-sysid } client { sy-mandt }; target system: { mv_remote_sid } via RFC destination `{ p_dest }`| TO rt_lines.
    APPEND |- Packages: { lv_packages }; object types: { lv_types }| TO rt_lines.
    APPEND |- Objects: { mv_obj_used } of { mv_obj_total }; includes compared: { mv_incl_count }| TO rt_lines.
    APPEND |- Result (includes): { lv_equal } equal, { lv_diff } different, { lv_comm } different in comments only, |
        && |{ lv_missing } missing in target, { lv_empty } missing but only comments locally, { lv_error } errors| TO rt_lines.
    APPEND |- Objects missing in target as a whole (no TADIR entry, no include): { lv_objmiss } - one row each, |
        && |their includes are not counted above| TO rt_lines.
    APPEND |- Status normalization: trailing blanks ignored { yes_no( p_trail ) }, blank lines ignored { yes_no( p_blank ) }, |
        && |case ignored { yes_no( p_case ) }, comments ignored { yes_no( p_comm ) }| TO rt_lines.
    APPEND |- Diffs show the RAW source. `-` = { mv_remote_sid } (target), `+` = { sy-sysid } (local); |
        && |{ p_ctx } context lines, max. { p_xmax } diff lines per include (0 = no limit)| TO rt_lines.
    APPEND |- Package differences (objects): { COND string( WHEN mv_pkg_off = abap_true THEN `not checked - ` && mv_pkg_info
                                                            ELSE |{ lines( mt_pkg_diff ) }| ) }| TO rt_lines.
    APPEND |- The target is read by include name, so a different package in the target does not cause MISSING| TO rt_lines.
    APPEND |- Read path: programs/function groups via version management (as RSVRSRS3), class/interface includes |
        && |via RPY_PROGRAM_READ; MISSING is only reported when both paths find nothing| TO rt_lines.
    APPEND |- Class method includes are matched by method name via TMDIR (include numbers differ per system)|
        && COND string( WHEN mv_meth_off = abap_true THEN | - { mv_meth_info }| ) TO rt_lines.
    APPEND |- Class includes CS and CT are internal and not compared| TO rt_lines.
    APPEND |- Not covered: objects that exist only in the target, DDIC, screens, text elements, customizing| TO rt_lines.
    APPEND `` TO rt_lines.

    APPEND `## Summary` TO rt_lines.
    APPEND `` TO rt_lines.
    APPEND |\| Result \| Package { sy-sysid } \| Package { mv_remote_sid } \| Object \| Include \| |
        && |Lines { sy-sysid } \| Lines { mv_remote_sid } \| |
        && |Changed { sy-sysid } \| Changed { mv_remote_sid } \| Message \|| TO rt_lines.
    APPEND `|---|---|---|---|---|---:|---:|---|---|---|` TO rt_lines.
    LOOP AT mt_result INTO DATA(ls_r) WHERE ( status <> c_equal AND status <> c_empty ) OR pkg_diff = abap_true.
      APPEND |\| { ls_r-status } \| `{ ls_r-devclass }` \| |
          && COND string( WHEN ls_r-devclass_rem IS INITIAL THEN `-` ELSE |`{ ls_r-devclass_rem }`| )
          && | \| { ls_r-object } `{ ls_r-obj_name }` \| `{ ls_r-include }`|
          && COND string( WHEN ls_r-include_rem IS NOT INITIAL THEN | (target `{ ls_r-include_rem }`)| )
          && | \| |
          && |{ ls_r-lines_loc } \| { ls_r-lines_rem } \| |
          && |{ ls_r-unam_loc } { fmt_date( ls_r-udat_loc ) } \| { ls_r-unam_rem } { fmt_date( ls_r-udat_rem ) } \| |
          && |{ ls_r-message } \|| TO rt_lines.
    ENDLOOP.
    IF lv_diff + lv_comm + lv_missing + lv_error + lv_objmiss = 0 AND mt_pkg_diff IS INITIAL.
      APPEND `| - | - | - | - | all includes equal | | | | | |` TO rt_lines.
    ENDIF.
    APPEND `` TO rt_lines.
    APPEND `Line counts in the summary are after normalization.` TO rt_lines.
    APPEND `` TO rt_lines.

    IF mt_pkg_diff IS NOT INITIAL.
      APPEND `## Package assignment differences` TO rt_lines.
      APPEND `` TO rt_lines.
      APPEND |\| Object type \| Object \| Package { sy-sysid } \| Package { mv_remote_sid } \|| TO rt_lines.
      APPEND `|---|---|---|---|` TO rt_lines.
      LOOP AT mt_pkg_diff INTO DATA(ls_p).
        APPEND |\| { ls_p-object } \| `{ ls_p-obj_name }` \| `{ ls_p-devclass }` \| |
            && COND string( WHEN ls_p-state = 'N' THEN `no TADIR entry` ELSE |`{ ls_p-devclass_rem }`| )
            && | \|| TO rt_lines.
      ENDLOOP.
      APPEND `` TO rt_lines.
    ENDIF.

    APPEND `## Details` TO rt_lines.
    APPEND `` TO rt_lines.
    APPEND LINES OF mt_export TO rt_lines.
  ENDMETHOD.

  METHOD write_export.
    DATA(lt_doc) = export_document( ).
    DATA lt_info TYPE string_table.

    " PC download - dialog only
    IF p_xpc IS NOT INITIAL.
      IF sy-batch = abap_true.
        APPEND `PC export skipped in background` TO lt_info.
      ELSE.
        cl_gui_frontend_services=>gui_download(
          EXPORTING
            filename = p_xpc
            filetype = 'ASC'
            codepage = '4110'   " UTF-8
          CHANGING
            data_tab = lt_doc
          EXCEPTIONS
            OTHERS   = 1 ).
        IF sy-subrc = 0.
          APPEND |Exported to { p_xpc }| TO lt_info.
        ELSE.
          APPEND |PC export to { p_xpc } failed| TO lt_info.
        ENDIF.
      ENDIF.
    ENDIF.

    " Application server - dialog and background
    IF p_xsrv IS NOT INITIAL.
      CALL FUNCTION 'AUTHORITY_CHECK_DATASET'
        EXPORTING
          program          = sy-repid
          activity         = 'WRITE'
          filename         = CONV authb-filename( p_xsrv )
        EXCEPTIONS
          no_authority     = 1
          activity_unknown = 2
          OTHERS           = 3.
      IF sy-subrc <> 0.
        APPEND |No authorization to write { p_xsrv }| TO lt_info.
      ELSE.
        TRY.
            OPEN DATASET p_xsrv FOR OUTPUT IN TEXT MODE ENCODING UTF-8.
            IF sy-subrc <> 0.
              APPEND |Cannot open { p_xsrv } on the application server| TO lt_info.
            ELSE.
              LOOP AT lt_doc INTO DATA(lv_line).
                TRANSFER lv_line TO p_xsrv.
              ENDLOOP.
              CLOSE DATASET p_xsrv.
              APPEND |Exported to server file { p_xsrv }| TO lt_info.
            ENDIF.
          CATCH cx_sy_file_access_error INTO DATA(lx_file).
            APPEND |Server export failed: { lx_file->get_text( ) }| TO lt_info.
        ENDTRY.
      ENDIF.
    ENDIF.

    mv_export_info = concat_lines_of( table = lt_info sep = `; ` ).
  ENDMETHOD.

  METHOD fmt_date.
    rv_text = COND #( WHEN iv_date IS INITIAL THEN `-` ELSE |{ iv_date DATE = ISO }| ).
  ENDMETHOD.

  METHOD yes_no.
    rv_text = COND #( WHEN iv_flag = abap_true THEN `yes` ELSE `no` ).
  ENDMETHOD.

ENDCLASS.

*----------------------------------------------------------------------*
* RFC target (production)
*----------------------------------------------------------------------*
CLASS lcl_rfc_target IMPLEMENTATION.

  METHOD constructor.
    mv_dest       = iv_dest.
    mv_allow_self = iv_allow_self.
  ENDMETHOD.

  METHOD lif_target~connect.
    DATA ls_info TYPE rfcsi.
    DATA lv_msg  TYPE char255.

    CALL FUNCTION 'RFC_SYSTEM_INFO' DESTINATION mv_dest
      IMPORTING
        rfcsi_export          = ls_info
      EXCEPTIONS
        system_failure        = 1 MESSAGE lv_msg
        communication_failure = 2 MESSAGE lv_msg
        OTHERS                = 3.
    IF sy-subrc <> 0.
      rv_error = |Destination { mv_dest } not reachable: { lv_msg }|.
      RETURN.
    ENDIF.

    mv_sysid = ls_info-rfcsysid.
    IF mv_sysid = sy-sysid AND mv_allow_self = abap_false.
      rv_error = |Destination { mv_dest } points to the local system { sy-sysid }|.
    ENDIF.
  ENDMETHOD.

  METHOD lif_target~sysid.
    rv_sysid = mv_sysid.
  ENDMETHOD.

  METHOD lif_target~read_include.
    " Class and interface includes cannot be read via version management
    " with object type REPS (A5) - read them with RPY_PROGRAM_READ.
    " Programs and function groups: version management first (same path
    " as RSVRSRS3); a NO_VERSION is double-checked with RPY_PROGRAM_READ.
    IF iv_object = 'CLAS' OR iv_object = 'INTF'.
      rs_read = read_rpy( iv_include ).
      RETURN.
    ENDIF.
    rs_read = read_vrs( iv_include ).
    IF rs_read-subrc = 1.
      rs_read = read_rpy( iv_include ).
    ENDIF.
  ENDMETHOD.

  METHOD lif_target~read_tadir.
    " No parentheses in the WHERE clause (blocked in some systems)
    DATA lt_options TYPE STANDARD TABLE OF rfc_db_opt WITH EMPTY KEY.
    DATA lt_fields  TYPE STANDARD TABLE OF rfc_db_fld WITH EMPTY KEY.
    DATA lt_data    TYPE STANDARD TABLE OF tab512 WITH EMPTY KEY.
    DATA lv_msg     TYPE char255.

    lt_options = VALUE #( ( text = |PGMID = 'R3TR' AND OBJECT = '{ iv_object }'| )
                          ( text = |AND OBJ_NAME = '{ iv_obj_name }'| ) ).
    lt_fields  = VALUE #( ( fieldname = 'DEVCLASS' ) ).

    CALL FUNCTION 'RFC_READ_TABLE' DESTINATION mv_dest
      EXPORTING
        query_table           = 'TADIR'
        rowcount              = 1
      TABLES
        options               = lt_options
        fields                = lt_fields
        data                  = lt_data
      EXCEPTIONS
        table_not_available   = 1
        table_without_data    = 2
        option_not_valid      = 3
        field_not_valid       = 4
        not_authorized        = 5
        data_buffer_exceeded  = 6
        system_failure        = 7 MESSAGE lv_msg
        communication_failure = 8 MESSAGE lv_msg
        OTHERS                = 9.
    CASE sy-subrc.
      WHEN 0.
        IF lt_data IS INITIAL.
          rs_info-subrc = 1.
        ELSE.
          rs_info-devclass = condense( CONV string( lt_data[ 1 ]-wa ) ).
        ENDIF.
      WHEN 2.
        rs_info-subrc = 1.
      WHEN OTHERS.
        rs_info-subrc   = 4.
        rs_info-message = |RFC_READ_TABLE on TADIR failed |
                       && |(rc { sy-subrc }{ COND string( WHEN lv_msg IS NOT INITIAL THEN |, { lv_msg }| ) })|.
    ENDCASE.
  ENDMETHOD.

  METHOD lif_target~read_tmdir.
    " No parentheses in the WHERE clause (blocked in some systems)
    DATA lt_options TYPE STANDARD TABLE OF rfc_db_opt WITH EMPTY KEY.
    DATA lt_fields  TYPE STANDARD TABLE OF rfc_db_fld WITH EMPTY KEY.
    DATA lt_data    TYPE STANDARD TABLE OF tab512 WITH EMPTY KEY.
    DATA lv_msg     TYPE char255.
    DATA lv_indx    TYPE string.
    DATA lv_name    TYPE string.

    CLEAR: et_tmdir, ev_error.
    lt_options = VALUE #( ( text = |CLASSNAME = '{ iv_class }'| ) ).
    lt_fields  = VALUE #( ( fieldname = 'METHODINDX' ) ( fieldname = 'METHODNAME' ) ).
    CALL FUNCTION 'RFC_READ_TABLE' DESTINATION mv_dest
      EXPORTING
        query_table           = 'TMDIR'
        delimiter             = '|'
      TABLES
        options               = lt_options
        fields                = lt_fields
        data                  = lt_data
      EXCEPTIONS
        table_not_available   = 1
        table_without_data    = 2
        option_not_valid      = 3
        field_not_valid       = 4
        not_authorized        = 5
        data_buffer_exceeded  = 6
        system_failure        = 7 MESSAGE lv_msg
        communication_failure = 8 MESSAGE lv_msg
        OTHERS                = 9.
    IF sy-subrc = 2.
      RETURN. " class has no methods in the target
    ELSEIF sy-subrc <> 0.
      ev_error = |RFC_READ_TABLE on TMDIR in { mv_sysid } failed |
              && |(rc { sy-subrc }{ COND string( WHEN lv_msg IS NOT INITIAL THEN |, { lv_msg }| ) })|.
      RETURN.
    ENDIF.

    LOOP AT lt_data INTO DATA(ls_data).
      SPLIT ls_data-wa AT '|' INTO lv_indx lv_name.
      CONDENSE: lv_indx, lv_name.
      IF lv_indx CN '0123456789' OR lv_indx IS INITIAL.
        CONTINUE.
      ENDIF.
      APPEND VALUE #( methodindx = CONV #( lv_indx ) methodname = lv_name ) TO et_tmdir.
    ENDLOOP.
  ENDMETHOD.

  METHOD read_vrs.
    " (A1) VERIFIED in S4H (release 758), 14.12.2026:
    "      RSVRSRS3 -> include RSVCRSST, FORM GET_VERSIONS calls
    "      SVRS_GET_REPS_FROM_OBJECT *locally* and passes the destination
    "      as importing parameter DESTINATION (there is no
    "      CALL FUNCTION ... DESTINATION in RSVRSRS3). For OBJECT_TYPE
    "      'REPS' that module delegates to SVRS_GET_VERSION_REPS_40, which
    "      reads remotely via CALL FUNCTION ... DESTINATION.
    "      We call SVRS_GET_VERSION_REPS_40 directly: same path, but the
    "      exceptions SYSTEM_FAILURE / COMMUNICATION_FAILURE stay separate.
    "      The wrapper maps them to NO_VERSION, so a connection error
    "      would look like "missing in target".
    " (A2) VERIFIED: include RSVCVDCT, NULL_VERSNO = '00000';
    "      SVRS_GET_VERSION_LOCAL reads the active version from the
    "      repository for NULL_VERSNO/ACTI_VERSNO. '99999' (MODI_VERSNO)
    "      would be the inactive version.
    DATA lt_repos TYPE STANDARD TABLE OF abaptxt255.
    DATA lt_trdir TYPE STANDARD TABLE OF trdir.

    rs_read-via = 'VRS'.

    CALL FUNCTION 'SVRS_GET_VERSION_REPS_40'
      EXPORTING
        destination           = mv_dest
        object_name           = CONV vrsd-objname( iv_include )
        versno                = '00000'
      TABLES
        repos_tab             = lt_repos
        trdir_tab             = lt_trdir
      EXCEPTIONS
        no_version            = 1
        system_failure        = 2
        communication_failure = 3
        OTHERS                = 4.
    rs_read-subrc = sy-subrc.

    " The module raises the RFC exceptions without a message, so sy-msg*
    " may still hold an older message. Use fixed texts instead.
    CASE rs_read-subrc.
      WHEN 2.
        rs_read-message = |System failure in { mv_dest } while reading { iv_include }|.
      WHEN 3.
        rs_read-message = |Communication failure with { mv_dest } while reading { iv_include }|.
      WHEN 4.
        rs_read-message = |Unexpected error while reading { iv_include }|.
    ENDCASE.

    IF rs_read-subrc = 0 AND lt_repos IS INITIAL AND lt_trdir IS INITIAL.
      rs_read-subrc = 1. " empty result = does not exist in target
    ENDIF.
    IF rs_read-subrc <> 0.
      RETURN.
    ENDIF.

    rs_read-source = VALUE #( FOR ls_line IN lt_repos ( CONV string( ls_line-line ) ) ).
    DATA(ls_trdir) = VALUE trdir( lt_trdir[ 1 ] OPTIONAL ).
    rs_read-unam = ls_trdir-unam.
    rs_read-udat = ls_trdir-udat.
  ENDMETHOD.

  METHOD read_rpy.
    " (A5) RPY_PROGRAM_READ in the target: READ REPORT of the include
    "      (active version for a user without inactive versions, i.e. the
    "      RFC user in Q/P). WITH_LOWERCASE = 'X' keeps the original case.
    "      NOT_FOUND = no TRDIR entry in the target.
    DATA lt_src  TYPE STANDARD TABLE OF abaptxt255.
    DATA ls_info TYPE rpy_prog.
    DATA lv_msg  TYPE char255.

    rs_read-via = 'RPY'.

    CALL FUNCTION 'RPY_PROGRAM_READ' DESTINATION mv_dest
      EXPORTING
        program_name          = iv_include
        with_includelist      = space
        only_source           = abap_true
        with_lowercase        = abap_true
      IMPORTING
        prog_inf              = ls_info
      TABLES
        source_extended       = lt_src
      EXCEPTIONS
        cancelled             = 1
        not_found             = 2
        permission_error      = 3
        system_failure        = 4 MESSAGE lv_msg
        communication_failure = 5 MESSAGE lv_msg
        OTHERS                = 6.
    CASE sy-subrc.
      WHEN 0.
        rs_read-subrc = 0.
      WHEN 2.
        rs_read-subrc = 1.
        RETURN.
      WHEN 3.
        rs_read-subrc   = 4.
        rs_read-message = |No display authorization (S_DEVELOP) for { iv_include } in { mv_sysid }|.
        RETURN.
      WHEN 4 OR 5.
        rs_read-subrc   = sy-subrc - 2. " 2 system failure, 3 communication failure
        rs_read-message = |RFC error reading { iv_include } from { mv_dest }: { lv_msg }|.
        RETURN.
      WHEN OTHERS.
        rs_read-subrc   = 4.
        rs_read-message = |RPY_PROGRAM_READ failed for { iv_include } (rc { sy-subrc })|.
        RETURN.
    ENDCASE.

    rs_read-source = VALUE #( FOR ls_line IN lt_src ( CONV string( ls_line-line ) ) ).
    rs_read-unam   = ls_info-mod_user.
    rs_read-udat   = ls_info-mod_date.
  ENDMETHOD.

ENDCLASS.

*----------------------------------------------------------------------*
* Unit tests - run in the development system only (e.g. S4H via ADT).
* Fixtures in $TMP: ZDZ_T_PROG (+ ZDZ_T_PROG_I01, ZDZ_T_PROG_EMPTY),
* ZCL_DZ_T_CLASS, ZIF_DZ_T_INTF - sources in abap/test of the repo.
*----------------------------------------------------------------------*
CLASS lcl_fake_target DEFINITION FINAL FOR TESTING.
  PUBLIC SECTION.
    INTERFACES lif_target.
    TYPES:
      BEGIN OF ty_src,
        include TYPE progname,
        source  TYPE string_table,
      END OF ty_src.
    DATA mt_src         TYPE HASHED TABLE OF ty_src WITH UNIQUE KEY include.
    DATA mt_error       TYPE HASHED TABLE OF progname WITH UNIQUE KEY table_line.
    DATA mt_tmdir       TYPE lif_target=>tt_tmdir.
    DATA mv_tmdir_error TYPE string.
    DATA mv_devclass    TYPE devclass.  " initial = no TADIR entry in the target
    DATA mv_tadir_error TYPE abap_bool.
    METHODS add_source
      IMPORTING iv_include TYPE progname
                it_source  TYPE string_table.
ENDCLASS.

CLASS lcl_fake_target IMPLEMENTATION.

  METHOD lif_target~connect.
    CLEAR rv_error.
  ENDMETHOD.

  METHOD lif_target~sysid.
    rv_sysid = 'TGT'.
  ENDMETHOD.

  METHOD lif_target~read_include.
    rs_read-via = 'FAK'.
    IF line_exists( mt_error[ table_line = iv_include ] ).
      rs_read-subrc   = 3.
      rs_read-message = |Communication failure (fake) for { iv_include }|.
      RETURN.
    ENDIF.
    READ TABLE mt_src INTO DATA(ls_src) WITH TABLE KEY include = iv_include.
    IF sy-subrc <> 0.
      rs_read-subrc = 1.
      RETURN.
    ENDIF.
    rs_read-source = ls_src-source.
    rs_read-unam   = 'FAKE'.
    rs_read-udat   = sy-datum.
  ENDMETHOD.

  METHOD lif_target~read_tadir.
    IF mv_tadir_error = abap_true.
      rs_info-subrc   = 4.
      rs_info-message = `TADIR read failed (fake)`.
    ELSEIF mv_devclass IS INITIAL.
      rs_info-subrc = 1.
    ELSE.
      rs_info-devclass = mv_devclass.
    ENDIF.
  ENDMETHOD.

  METHOD lif_target~read_tmdir.
    et_tmdir = mt_tmdir.
    ev_error = mv_tmdir_error.
  ENDMETHOD.

  METHOD add_source.
    INSERT VALUE #( include = iv_include source = it_source ) INTO TABLE mt_src.
  ENDMETHOD.

ENDCLASS.

CLASS ltc_compare DEFINITION FINAL FOR TESTING RISK LEVEL HARMLESS DURATION SHORT.
  PRIVATE SECTION.
    CONSTANTS:
      c_class TYPE seoclsname VALUE 'ZCL_DZ_T_CLASS',
      c_prog  TYPE progname   VALUE 'ZDZ_T_PROG',
      c_i01   TYPE progname   VALUE 'ZDZ_T_PROG_I01',
      c_empty TYPE progname   VALUE 'ZDZ_T_PROG_EMPTY'.
    DATA mo_fake TYPE REF TO lcl_fake_target.
    DATA mo_app  TYPE REF TO lcl_app.

    METHODS setup.
    METHODS tadir_entry
      IMPORTING iv_object       TYPE trobjtype
                iv_name         TYPE sobj_name
      RETURNING VALUE(rs_tadir) TYPE tadir.
    METHODS local_source
      IMPORTING iv_include       TYPE progname
      RETURNING VALUE(rt_source) TYPE string_table.
    "! Fake target = exact copy of the local object (same include numbers)
    METHODS mirror_object IMPORTING is_tadir TYPE tadir.
    "! Fake target = copy of the fixture class, method numbers reversed
    METHODS mirror_class_renumbered IMPORTING iv_drop_method TYPE seocpdname OPTIONAL.
    METHODS run_compare
      IMPORTING is_tadir         TYPE tadir
      RETURNING VALUE(rt_result) TYPE lcl_app=>tt_result.
    METHODS result_of
      IMPORTING it_result        TYPE lcl_app=>tt_result
                iv_include       TYPE progname
      RETURNING VALUE(rs_result) TYPE lcl_app=>ty_result.

    METHODS include_name_encoding        FOR TESTING.
    METHODS include_name_matches_system  FOR TESTING.
    METHODS class_skips_cs_ct            FOR TESTING.
    METHODS class_identical              FOR TESTING.
    METHODS class_renumbered_is_equal    FOR TESTING.
    METHODS class_method_missing         FOR TESTING.
    METHODS program_identical            FOR TESTING.
    METHODS program_changed              FOR TESTING.
    METHODS missing_and_empty_includes   FOR TESTING.
    METHODS rfc_error_is_not_missing     FOR TESTING.
    METHODS package_differs              FOR TESTING.
    METHODS no_tadir_in_target           FOR TESTING.
    METHODS unified_diff_format          FOR TESTING.
    METHODS trivial_source               FOR TESTING.
    METHODS object_missing_collapsed     FOR TESTING.
    METHODS object_partly_missing        FOR TESTING.
    METHODS comments_only_difference     FOR TESTING.
    METHODS comments_ignored_is_equal    FOR TESTING.
ENDCLASS.

CLASS ltc_compare IMPLEMENTATION.

  METHOD setup.
    p_dest  = 'FAKE'.
    p_dry   = abap_false.
    p_trail = abap_true.
    p_blank = abap_true.
    p_case  = abap_false.
    p_comm  = abap_false.
    p_equal = abap_true.
    p_ctx   = 3.
    p_xmax  = 400.
    p_xmsrc = abap_false.
    CLEAR: p_xpc, p_xsrv, s_incl, s_incl[].
    mo_fake = NEW #( ).
    mo_fake->mv_devclass = '$TMP'.
    mo_app = NEW #( mo_fake ).
  ENDMETHOD.

  METHOD tadir_entry.
    SELECT SINGLE * FROM tadir
      WHERE pgmid = 'R3TR' AND object = @iv_object AND obj_name = @iv_name
      INTO @rs_tadir.
    IF sy-subrc <> 0.
      cl_abap_unit_assert=>fail( msg = |Fixture { iv_object } { iv_name } missing - see abap/test in the repo| ).
    ENDIF.
  ENDMETHOD.

  METHOD local_source.
    READ REPORT iv_include INTO rt_source STATE 'A'.
    cl_abap_unit_assert=>assert_subrc( exp = 0 msg = |Cannot read { iv_include }| ).
  ENDMETHOD.

  METHOD mirror_object.
    LOOP AT mo_app->get_includes( is_tadir ) INTO DATA(lv_incl).
      SELECT SINGLE name FROM trdir WHERE name = @lv_incl INTO @DATA(lv_exists).
      IF sy-subrc = 0.
        mo_fake->add_source( iv_include = lv_incl it_source = local_source( lv_incl ) ).
      ENDIF.
    ENDLOOP.
    IF is_tadir-object = 'CLAS'.
      SELECT methodindx, methodname FROM tmdir
        WHERE classname = @is_tadir-obj_name AND methodindx <> 0
        INTO TABLE @DATA(lt_tm).
      mo_fake->mt_tmdir = VALUE #( FOR ls_tm IN lt_tm ( methodindx = ls_tm-methodindx
                                                        methodname = ls_tm-methodname ) ).
    ENDIF.
  ENDMETHOD.

  METHOD mirror_class_renumbered.
    DATA(ls_tadir) = tadir_entry( iv_object = 'CLAS' iv_name = CONV #( c_class ) ).
    cl_oo_classname_service=>get_all_method_includes(
      EXPORTING  clsname            = c_class
      RECEIVING  result             = DATA(lt_mwi)
      EXCEPTIONS OTHERS             = 1 ).
    cl_abap_unit_assert=>assert_subrc( exp = 0 msg = 'Method includes of the fixture class not found' ).

    " Section and local includes: same names in the target
    LOOP AT mo_app->get_includes( ls_tadir ) INTO DATA(lv_incl).
      IF line_exists( lt_mwi[ incname = lv_incl ] ).
        CONTINUE.
      ENDIF.
      SELECT SINGLE name FROM trdir WHERE name = @lv_incl INTO @DATA(lv_exists).
      IF sy-subrc = 0.
        mo_fake->add_source( iv_include = lv_incl it_source = local_source( lv_incl ) ).
      ENDIF.
    ENDLOOP.

    " Method includes: reversed numbering in the target (CM001 <-> CM00n)
    SORT lt_mwi BY incname.
    DATA(lv_count) = lines( lt_mwi ).
    LOOP AT lt_mwi INTO DATA(ls_mwi).
      DATA(lv_index) = lv_count - sy-tabix + 1.
      IF ls_mwi-cpdkey-cpdname = iv_drop_method.
        CONTINUE.
      ENDIF.
      APPEND VALUE #( methodindx = lv_index methodname = ls_mwi-cpdkey-cpdname ) TO mo_fake->mt_tmdir.
      mo_fake->add_source( iv_include = mo_app->method_include_name( iv_class = c_class iv_index = lv_index )
                           it_source  = local_source( ls_mwi-incname ) ).
    ENDLOOP.
  ENDMETHOD.

  METHOD run_compare.
    mo_app->compare_objects( VALUE #( ( is_tadir ) ) ).
    rt_result = mo_app->mt_result.
    cl_abap_unit_assert=>assert_not_initial( act = rt_result msg = 'No includes compared' ).
  ENDMETHOD.

  METHOD result_of.
    READ TABLE it_result INTO rs_result WITH KEY include = iv_include.
    cl_abap_unit_assert=>assert_subrc( exp = 0 msg = |No result row for { iv_include }| ).
  ENDMETHOD.

  METHOD include_name_encoding.
    DATA(lv_root) = |ZCL_DZ_T_CLASS{ repeat( val = `=` occ = 16 ) }CM|.
    cl_abap_unit_assert=>assert_equals( exp = CONV progname( |{ lv_root }002| )
                                        act = mo_app->method_include_name( iv_class = c_class iv_index = 2 ) ).
    cl_abap_unit_assert=>assert_equals( exp = CONV progname( |{ lv_root }00E| )
                                        act = mo_app->method_include_name( iv_class = c_class iv_index = 14 ) ).
    cl_abap_unit_assert=>assert_equals( exp = CONV progname( |{ lv_root }00X| )
                                        act = mo_app->method_include_name( iv_class = c_class iv_index = 33 ) ).
    cl_abap_unit_assert=>assert_equals( exp = CONV progname( |{ lv_root }014| )
                                        act = mo_app->method_include_name( iv_class = c_class iv_index = 40 ) ).
    cl_abap_unit_assert=>assert_equals( exp = CONV progname( |{ lv_root }01A| )
                                        act = mo_app->method_include_name( iv_class = c_class iv_index = 46 ) ).
  ENDMETHOD.

  METHOD include_name_matches_system.
    " Encoding must match what the system itself uses (A6)
    SELECT methodindx, methodname FROM tmdir
      WHERE classname = @c_class AND methodindx <> 0
      INTO TABLE @DATA(lt_tm).
    cl_abap_unit_assert=>assert_not_initial( act = lt_tm msg = 'Fixture class has no methods' ).
    LOOP AT lt_tm INTO DATA(ls_tm).
      cl_abap_unit_assert=>assert_equals(
        exp = cl_oo_classname_service=>get_method_include( VALUE #( clsname = c_class cpdname = ls_tm-methodname ) )
        act = mo_app->method_include_name( iv_class = c_class iv_index = CONV #( ls_tm-methodindx ) )
        msg = |Method { ls_tm-methodname }| ).
    ENDLOOP.
  ENDMETHOD.

  METHOD class_skips_cs_ct.
    LOOP AT mo_app->get_includes( tadir_entry( iv_object = 'CLAS' iv_name = CONV #( c_class ) ) ) INTO DATA(lv_incl).
      cl_abap_unit_assert=>assert_false(
        act = xsdbool( strlen( lv_incl ) = 32 AND ( lv_incl+30(2) = 'CS' OR lv_incl+30(2) = 'CT' ) )
        msg = |{ lv_incl } must not be compared| ).
    ENDLOOP.
  ENDMETHOD.

  METHOD class_identical.
    DATA(ls_tadir) = tadir_entry( iv_object = 'CLAS' iv_name = CONV #( c_class ) ).
    mirror_object( ls_tadir ).
    LOOP AT run_compare( ls_tadir ) INTO DATA(ls_r).
      cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_equal act = ls_r-status
                                          msg = |{ ls_r-include }: { ls_r-message }| ).
      cl_abap_unit_assert=>assert_initial( act = ls_r-include_rem msg = |{ ls_r-include } must not be remapped| ).
    ENDLOOP.
  ENDMETHOD.

  METHOD class_renumbered_is_equal.
    " B4D/B4Q case: same methods, different CMnnn numbers (A6)
    mirror_class_renumbered( ).
    DATA(lt_res) = run_compare( tadir_entry( iv_object = 'CLAS' iv_name = CONV #( c_class ) ) ).
    LOOP AT lt_res INTO DATA(ls_r).
      cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_equal act = ls_r-status
                                          msg = |{ ls_r-include }: { ls_r-message }| ).
    ENDLOOP.
    DATA(lv_mapped) = REDUCE i( INIT c = 0 FOR r IN lt_res WHERE ( include_rem IS NOT INITIAL ) NEXT c = c + 1 ).
    cl_abap_unit_assert=>assert_equals( exp = 4 act = lv_mapped
                                        msg = 'All 4 method includes must be mapped to another number' ).
  ENDMETHOD.

  METHOD class_method_missing.
    mirror_class_renumbered( iv_drop_method = 'GAMMA' ).
    DATA(lt_res) = run_compare( tadir_entry( iv_object = 'CLAS' iv_name = CONV #( c_class ) ) ).
    DATA(lv_missing) = REDUCE i( INIT c = 0 FOR r IN lt_res WHERE ( status = lcl_app=>c_missing ) NEXT c = c + 1 ).
    cl_abap_unit_assert=>assert_equals( exp = 1 act = lv_missing msg = 'Exactly one method must be missing' ).
    READ TABLE lt_res INTO DATA(ls_r) WITH KEY status = lcl_app=>c_missing.
    cl_abap_unit_assert=>assert_equals( exp = 'GAMMA' act = ls_r-method ).
    cl_abap_unit_assert=>assert_char_cp( exp = '*GAMMA*' act = ls_r-message ).
  ENDMETHOD.

  METHOD program_identical.
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    DATA(lt_res) = run_compare( ls_tadir ).
    cl_abap_unit_assert=>assert_equals( exp = 3 act = lines( lt_res ) msg = 'Main program and 2 includes expected' ).
    LOOP AT lt_res INTO DATA(ls_r).
      cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_equal act = ls_r-status
                                          msg = |{ ls_r-include }: { ls_r-message }| ).
    ENDLOOP.
  ENDMETHOD.

  METHOD program_changed.
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    ASSIGN mo_fake->mt_src[ include = c_i01 ] TO FIELD-SYMBOL(<ls_src>).
    cl_abap_unit_assert=>assert_subrc( exp = 0 ).
    APPEND `  WRITE / 'changed in target'.` TO <ls_src>-source.
    DATA(ls_r) = result_of( it_result = run_compare( ls_tadir ) iv_include = c_i01 ).
    cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_diff act = ls_r-status ).
    cl_abap_unit_assert=>assert_differs( exp = 0 act = ls_r-first_diff ).
  ENDMETHOD.

  METHOD missing_and_empty_includes.
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    DELETE TABLE mo_fake->mt_src WITH TABLE KEY include = c_i01.
    DELETE TABLE mo_fake->mt_src WITH TABLE KEY include = c_empty.
    DATA(lt_res) = run_compare( ls_tadir ).
    cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_missing
                                        act = result_of( it_result = lt_res iv_include = c_i01 )-status ).
    cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_empty
                                        act = result_of( it_result = lt_res iv_include = c_empty )-status ).
  ENDMETHOD.

  METHOD rfc_error_is_not_missing.
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    INSERT c_i01 INTO TABLE mo_fake->mt_error.
    DATA(ls_r) = result_of( it_result = run_compare( ls_tadir ) iv_include = c_i01 ).
    cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_error act = ls_r-status ).
    cl_abap_unit_assert=>assert_not_initial( act = ls_r-message ).
  ENDMETHOD.

  METHOD package_differs.
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    mo_fake->mv_devclass = 'ZOTHER'.
    LOOP AT run_compare( ls_tadir ) INTO DATA(ls_r).
      cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_equal act = ls_r-status ).
      cl_abap_unit_assert=>assert_true( act = ls_r-pkg_diff msg = |{ ls_r-include }| ).
      cl_abap_unit_assert=>assert_equals( exp = 'ZOTHER' act = ls_r-devclass_rem ).
      cl_abap_unit_assert=>assert_char_cp( exp = '*ZOTHER*' act = ls_r-message ).
    ENDLOOP.
    cl_abap_unit_assert=>assert_equals( exp = 1 act = lines( mo_app->mt_pkg_diff ) ).
  ENDMETHOD.

  METHOD no_tadir_in_target.
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    CLEAR mo_fake->mv_devclass.
    DATA(ls_r) = result_of( it_result = run_compare( ls_tadir ) iv_include = c_prog ).
    cl_abap_unit_assert=>assert_true( act = ls_r-pkg_diff ).
    cl_abap_unit_assert=>assert_initial( act = ls_r-devclass_rem ).
    cl_abap_unit_assert=>assert_char_cp( exp = '*No TADIR*' act = ls_r-message ).
  ENDMETHOD.

  METHOD unified_diff_format.
    " Same example as the probe of SVRS_COMPUTE_DELTA_REPS (A4)
    DATA(lt_act) = mo_app->unified_diff(
      it_old       = VALUE #( ( `a` ) ( `b` ) ( `c` ) ( `d` ) ( `e` ) ( `f` ) )
      it_new       = VALUE #( ( `a` ) ( `c` ) ( `NEW1` ) ( `d` ) ( `e-mod` ) ( `f` ) ( `g` ) )
      iv_old_label = `OLD`
      iv_new_label = `NEW` ).
    cl_abap_unit_assert=>assert_equals(
      act = lt_act
      exp = VALUE string_table( ( `--- OLD` ) ( `+++ NEW` ) ( `@@ -1,6 +1,7 @@` )
                                ( ` a` ) ( `-b` ) ( ` c` ) ( `+NEW1` ) ( ` d` )
                                ( `-e` ) ( `+e-mod` ) ( ` f` ) ( `+g` ) ) ).
  ENDMETHOD.

  METHOD trivial_source.
    cl_abap_unit_assert=>assert_true( act = mo_app->is_trivial( local_source( c_empty ) ) ).
    cl_abap_unit_assert=>assert_false( act = mo_app->is_trivial( local_source( c_i01 ) ) ).
    cl_abap_unit_assert=>assert_true(
      act = mo_app->is_trivial( VALUE #( ( `* comment` ) ( `` ) ( `   " also a comment` ) ) ) ).
  ENDMETHOD.

  METHOD object_missing_collapsed.
    " No TADIR entry and no include in the target -> one row, one section (A7)
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    CLEAR mo_fake->mv_devclass.
    mo_app->mv_export = abap_true.
    DATA(lt_res) = run_compare( ls_tadir ).
    cl_abap_unit_assert=>assert_equals( exp = 1 act = lines( lt_res ) msg = 'One row for the object expected' ).
    DATA(ls_r) = lt_res[ 1 ].
    cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_obj_miss act = ls_r-status ).
    cl_abap_unit_assert=>assert_true( act = ls_r-pkg_diff ).
    cl_abap_unit_assert=>assert_char_cp( exp = '*none of 3 includes*' act = ls_r-message ).
    cl_abap_unit_assert=>assert_equals( exp = 3 act = mo_app->mv_incl_count ).
    DATA(lv_sections) = REDUCE i( INIT c = 0 FOR l IN mo_app->mt_export
                                  WHERE ( table_line CP '###### *' ) NEXT c = c + 1 ).
    cl_abap_unit_assert=>assert_equals( exp = 1 act = lv_sections msg = 'One export section for the object' ).
    cl_abap_unit_assert=>assert_false( act = xsdbool( line_exists( mo_app->mt_export[ table_line = '````abap' ] ) )
                                       msg = 'No source without P_XMSRC' ).
  ENDMETHOD.

  METHOD object_partly_missing.
    " No TADIR entry, but includes exist in the target -> include rows stay
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    DELETE TABLE mo_fake->mt_src WITH TABLE KEY include = c_i01.
    CLEAR mo_fake->mv_devclass.
    mo_app->mv_export = abap_true.
    DATA(lt_res) = run_compare( ls_tadir ).
    cl_abap_unit_assert=>assert_equals( exp = 3 act = lines( lt_res ) ).
    cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_missing
                                        act = result_of( it_result = lt_res iv_include = c_i01 )-status ).
    DATA(lv_sections) = REDUCE i( INIT c = 0 FOR l IN mo_app->mt_export
                                  WHERE ( table_line CP '###### *' ) NEXT c = c + 1 ).
    cl_abap_unit_assert=>assert_equals( exp = 1 act = lv_sections msg = 'Buffered section for the missing include' ).
  ENDMETHOD.

  METHOD comments_only_difference.
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    ASSIGN mo_fake->mt_src[ include = c_i01 ] TO FIELD-SYMBOL(<ls_src>).
    cl_abap_unit_assert=>assert_subrc( exp = 0 ).
    INSERT `*   generation date: 01.01.2020 at 00:00:00` INTO <ls_src>-source INDEX 2.
    APPEND `  " trailing comment line` TO <ls_src>-source.
    DATA(ls_r) = result_of( it_result = run_compare( ls_tadir ) iv_include = c_i01 ).
    cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_diff_comm act = ls_r-status ).
  ENDMETHOD.

  METHOD comments_ignored_is_equal.
    p_comm = abap_true.
    DATA(ls_tadir) = tadir_entry( iv_object = 'PROG' iv_name = c_prog ).
    mirror_object( ls_tadir ).
    ASSIGN mo_fake->mt_src[ include = c_i01 ] TO FIELD-SYMBOL(<ls_src>).
    INSERT `* other comment` INTO <ls_src>-source INDEX 2.
    DATA(ls_r) = result_of( it_result = run_compare( ls_tadir ) iv_include = c_i01 ).
    cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_equal act = ls_r-status ).
  ENDMETHOD.

ENDCLASS.

CLASS ltc_loopback DEFINITION FINAL FOR TESTING RISK LEVEL HARMLESS DURATION SHORT.
  PRIVATE SECTION.
    METHODS all_fixtures_equal FOR TESTING.
ENDCLASS.

CLASS ltc_loopback IMPLEMENTATION.

  METHOD all_fixtures_equal.
    " Real RFC calls to the own system (destination NONE): exercises
    " RFC_SYSTEM_INFO, SVRS_GET_VERSION_REPS_40, RPY_PROGRAM_READ and
    " RFC_READ_TABLE on TADIR/TMDIR end to end. Same system on both
    " sides, so every include must be EQUAL. Would have caught (A5).
    DATA lt_tadir TYPE lcl_app=>tt_tadir.

    p_dest  = 'NONE'.
    p_dry   = abap_false.
    p_trail = abap_true.
    p_blank = abap_true.
    p_case  = abap_false.
    p_comm  = abap_false.
    p_equal = abap_true.
    p_ctx   = 3.
    p_xmax  = 400.
    p_xmsrc = abap_false.
    CLEAR: p_xpc, p_xsrv, s_incl, s_incl[].

    DATA(lo_target) = NEW lcl_rfc_target( iv_dest = 'NONE' iv_allow_self = abap_true ).
    cl_abap_unit_assert=>assert_initial( act = lo_target->lif_target~connect( ) ).
    DATA(lo_app) = NEW lcl_app( lo_target ).

    SELECT * FROM tadir
      WHERE pgmid = 'R3TR'
        AND obj_name IN ( 'ZDZ_T_PROG', 'ZCL_DZ_T_CLASS', 'ZIF_DZ_T_INTF' )
      INTO TABLE @lt_tadir.
    cl_abap_unit_assert=>assert_equals( exp = 3 act = lines( lt_tadir ) msg = 'Fixtures missing - see abap/test' ).

    lo_app->compare_objects( lt_tadir ).

    cl_abap_unit_assert=>assert_false( act = lo_app->mv_meth_off msg = lo_app->mv_meth_info ).
    cl_abap_unit_assert=>assert_false( act = lo_app->mv_pkg_off  msg = lo_app->mv_pkg_info ).
    cl_abap_unit_assert=>assert_not_initial( act = lo_app->mt_result ).
    LOOP AT lo_app->mt_result INTO DATA(ls_r).
      cl_abap_unit_assert=>assert_equals( exp = lcl_app=>c_equal act = ls_r-status
                                          msg = |{ ls_r-include } via { ls_r-via }: { ls_r-message }| ).
      cl_abap_unit_assert=>assert_false( act = ls_r-pkg_diff msg = |{ ls_r-include }| ).
    ENDLOOP.
    cl_abap_unit_assert=>assert_true( act = xsdbool( line_exists( lo_app->mt_result[ via = 'VRS' ] ) )
                                      msg = 'Program includes must be read via version management' ).
    cl_abap_unit_assert=>assert_true( act = xsdbool( line_exists( lo_app->mt_result[ via = 'RPY' ] ) )
                                      msg = 'Class/interface includes must be read via RPY_PROGRAM_READ' ).
  ENDMETHOD.

ENDCLASS.

START-OF-SELECTION.
  NEW lcl_app( NEW lcl_rfc_target( p_dest ) )->run( ).

*----------------------------------------------------------------------*
* Text elements (SE38 -> Goto -> Text Elements), max. 30 characters
*  Text symbols
*   B01  Selection
*   B02  Normalization
*   B03  Export (Markdown)
*  Selection texts
*   P_DEST   RFC destination (target)
*   S_DEVC   Package
*   S_TYPE   Object type
*   S_NAME   Object name
*   S_INCL   Include filter (namespace)
*   P_MAX    Max. objects (0 = no limit)
*   P_DRY    Dry run (count only)
*   P_TRAIL  Ignore trailing blanks
*   P_BLANK  Ignore blank lines
*   P_CASE   Ignore upper/lower case
*   P_COMM   Ignore comment lines
*   P_EQUAL  Show identical includes
*   P_XPC    Export file on PC (.md)
*   P_XSRV   Export file on server (.md)
*   P_CTX    Context lines in diff
*   P_XMAX   Max. diff lines per include
*   P_XMSRC  Export source of missing obj.
*----------------------------------------------------------------------*
