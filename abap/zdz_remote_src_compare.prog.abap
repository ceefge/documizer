*&---------------------------------------------------------------------*
*& Report ZDZ_REMOTE_SRC_COMPARE
*&---------------------------------------------------------------------*
*& Mass comparison of source code (active version) between the local
*& system (e.g. B4D) and a target system (e.g. B4Q/B4P) via an RFC
*& destination from SM59.
*&
*& Selection: packages -> TADIR (PROG, CLAS, INTF, FUGR)
*&            -> resolved down to include level
*&            -> local source (READ REPORT) vs. remote source
*&               (version management, same path as RSVRSRS3)
*& Output:    ALV with one status per include, hotspot -> RSVRSRS3
*&
*& Dry run:   resolves the selection and counts objects/includes and
*&            local lines without reading anything from the target.
*&
*& VERIFIED on 14.12.2026 against RSVRSRS3 in S4H (release 758):
*&  (A1) Remote read: SVRS_GET_VERSION_REPS_40 with importing parameter
*&       DESTINATION (see method READ_REMOTE).
*&  (A2) Version number of the active version is '00000'.
*&  (A3) Parameter names of RSVRSRS3 (see method SHOW_DIFF).
*&
*& Out of scope (version 1): objects that exist only in the target
*& system; DDIC; screens; text elements; customizing.
*&---------------------------------------------------------------------*
REPORT zdz_remote_src_compare.

TABLES tadir.
DATA gv_incl TYPE progname.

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

INITIALIZATION.
  s_type[] = VALUE #( sign = 'I' option = 'EQ'
                      ( low = 'PROG' ) ( low = 'CLAS' )
                      ( low = 'INTF' ) ( low = 'FUGR' ) ).
  " Compare customer includes only. Add own namespaces (/XYZ/*) if needed.
  s_incl[] = VALUE #( sign = 'I' option = 'CP'
                      ( low = 'Z*' )     ( low = 'Y*' )
                      ( low = 'LZ*' )    ( low = 'LY*' )
                      ( low = 'SAPLZ*' ) ( low = 'SAPLY*' ) ).

AT SELECTION-SCREEN ON p_max.
  IF p_max < 0.
    MESSAGE 'Maximum number of objects must not be negative' TYPE 'E'.
  ENDIF.

*----------------------------------------------------------------------*
* Application
*----------------------------------------------------------------------*
CLASS lcl_app DEFINITION FINAL.
  PUBLIC SECTION.
    TYPES:
      BEGIN OF ty_result,
        icon       TYPE icon_d,
        status     TYPE char20,
        devclass   TYPE devclass,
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
      END OF ty_result,
      tt_result TYPE STANDARD TABLE OF ty_result WITH EMPTY KEY.

    CONSTANTS:
      c_equal   TYPE char20 VALUE 'EQUAL',
      c_diff    TYPE char20 VALUE 'DIFFERENT',
      c_missing TYPE char20 VALUE 'MISSING IN TARGET',
      c_error   TYPE char20 VALUE 'ERROR',
      c_planned TYPE char20 VALUE 'PLANNED (DRY RUN)'.

    METHODS run.

  PRIVATE SECTION.
    TYPES tt_progname TYPE STANDARD TABLE OF progname WITH EMPTY KEY.

    DATA mt_result      TYPE tt_result.
    DATA mt_done        TYPE HASHED TABLE OF progname WITH UNIQUE KEY table_line.
    DATA mv_remote_sid  TYPE syst_sysid.
    DATA mv_obj_total   TYPE i.
    DATA mv_obj_used    TYPE i.
    DATA mv_incl_count  TYPE i.

    METHODS check_destination RETURNING VALUE(rv_ok) TYPE abap_bool.
    METHODS get_includes
      IMPORTING is_tadir           TYPE tadir
      RETURNING VALUE(rt_includes) TYPE tt_progname.
    METHODS compare_include
      IMPORTING is_tadir   TYPE tadir
                iv_include TYPE progname.
    METHODS read_remote
      IMPORTING iv_include TYPE progname
      EXPORTING et_source  TYPE string_table
                es_trdir   TYPE trdir
                ev_subrc   TYPE sysubrc
                ev_message TYPE char255.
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
    METHODS on_link_click FOR EVENT link_click OF cl_salv_events_table
      IMPORTING row column.
ENDCLASS.

CLASS lcl_app IMPLEMENTATION.

  METHOD run.
    IF check_destination( ) = abap_false.
      RETURN.
    ENDIF.

    SELECT * FROM tadir
      WHERE pgmid    = 'R3TR'
        AND object   IN @s_type
        AND obj_name IN @s_name
        AND devclass IN @s_devc
        AND delflag  = @space
      ORDER BY devclass, object, obj_name
      INTO TABLE @DATA(lt_tadir).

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

    LOOP AT lt_tadir INTO DATA(ls_tadir).
      cl_progress_indicator=>progress_indicate(
        i_text               = |{ ls_tadir-object } { ls_tadir-obj_name }|
        i_processed          = sy-tabix
        i_total              = mv_obj_used
        i_output_immediately = abap_false ).

      LOOP AT get_includes( ls_tadir ) INTO DATA(lv_include).
        " Compare includes shared by several objects only once
        INSERT lv_include INTO TABLE mt_done.
        IF sy-subrc = 0.
          compare_include( is_tadir = ls_tadir iv_include = lv_include ).
        ENDIF.
      ENDLOOP.
    ENDLOOP.

    mv_incl_count = lines( mt_result ).
    IF p_equal = abap_false AND p_dry = abap_false.
      DELETE mt_result WHERE status = c_equal.
    ENDIF.

    MESSAGE summary_text( ) TYPE 'S'.
    display( ).
  ENDMETHOD.

  METHOD check_destination.
    DATA ls_info TYPE rfcsi.
    DATA lv_msg  TYPE char255.

    CALL FUNCTION 'RFC_SYSTEM_INFO' DESTINATION p_dest
      IMPORTING
        rfcsi_export          = ls_info
      EXCEPTIONS
        system_failure        = 1 MESSAGE lv_msg
        communication_failure = 2 MESSAGE lv_msg
        OTHERS                = 3.
    IF sy-subrc <> 0.
      MESSAGE |Destination { p_dest } not reachable: { lv_msg }| TYPE 'S' DISPLAY LIKE 'E'.
      rv_ok = abap_false.
      RETURN.
    ENDIF.

    mv_remote_sid = ls_info-rfcsysid.
    IF mv_remote_sid = sy-sysid.
      MESSAGE |Destination { p_dest } points to the local system { sy-sysid }| TYPE 'S' DISPLAY LIKE 'E'.
      rv_ok = abap_false.
      RETURN.
    ENDIF.
    rv_ok = abap_true.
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

  METHOD compare_include.
    DATA lt_local TYPE string_table.

    " Only includes that exist locally in an active version
    SELECT SINGLE unam, udat FROM trdir
      WHERE name = @iv_include
      INTO @DATA(ls_trdir_local).
    IF sy-subrc <> 0.
      RETURN.
    ENDIF.

    APPEND INITIAL LINE TO mt_result ASSIGNING FIELD-SYMBOL(<r>).
    <r>-devclass = is_tadir-devclass.
    <r>-object   = is_tadir-object.
    <r>-obj_name = is_tadir-obj_name.
    <r>-include  = iv_include.
    <r>-unam_loc = ls_trdir_local-unam.
    <r>-udat_loc = ls_trdir_local-udat.

    READ REPORT iv_include INTO lt_local STATE 'A'.
    IF sy-subrc <> 0.
      <r>-icon    = icon_message_error.
      <r>-status  = c_error.
      <r>-message = 'Local source code not readable'.
      RETURN.
    ENDIF.

    normalize( CHANGING ct_source = lt_local ).
    <r>-lines_loc = lines( lt_local ).

    " Dry run: no remote access
    IF p_dry = abap_true.
      <r>-icon   = icon_light_out.
      <r>-status = c_planned.
      RETURN.
    ENDIF.

    read_remote( EXPORTING iv_include = iv_include
                 IMPORTING et_source  = DATA(lt_remote)
                           es_trdir   = DATA(ls_trdir_remote)
                           ev_subrc   = DATA(lv_subrc)
                           ev_message = <r>-message ).
    CASE lv_subrc.
      WHEN 0.
      WHEN 1.
        <r>-icon   = icon_yellow_light.
        <r>-status = c_missing.
        RETURN.
      WHEN OTHERS.
        <r>-icon   = icon_message_error.
        <r>-status = c_error.
        RETURN.
    ENDCASE.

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
    ENDIF.
  ENDMETHOD.

  METHOD read_remote.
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

    CLEAR: et_source, es_trdir, ev_message.

    CALL FUNCTION 'SVRS_GET_VERSION_REPS_40'
      EXPORTING
        destination           = p_dest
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
    ev_subrc = sy-subrc.

    " The module raises the RFC exceptions without a message, so sy-msg*
    " may still hold an older message. Use fixed texts instead.
    CASE ev_subrc.
      WHEN 2.
        ev_message = |System failure in { p_dest } while reading { iv_include }|.
      WHEN 3.
        ev_message = |Communication failure with { p_dest } while reading { iv_include }|.
      WHEN 4.
        ev_message = |Unexpected error while reading { iv_include }|.
    ENDCASE.

    IF ev_subrc = 0 AND lt_repos IS INITIAL AND lt_trdir IS INITIAL.
      ev_subrc = 1. " empty result = does not exist in target
    ENDIF.
    IF ev_subrc <> 0.
      RETURN.
    ENDIF.

    et_source = VALUE #( FOR ls_line IN lt_repos ( CONV string( ls_line-line ) ) ).
    es_trdir  = VALUE #( lt_trdir[ 1 ] OPTIONAL ).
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
    DATA(lv_includes) = mv_incl_count.
    DATA(lv_limit) = COND string(
      WHEN mv_obj_used < mv_obj_total
      THEN | (limited to { p_max } of { mv_obj_total } objects)| ).

    IF p_dry = abap_true.
      DATA(lv_lines) = REDUCE i( INIT n = 0 FOR r IN mt_result NEXT n = n + r-lines_loc ).
      rv_text = |Dry run: { mv_obj_used } objects, { lv_includes } includes, |
             && |{ lv_lines } lines would be compared{ lv_limit }|.
    ELSE.
      rv_text = |{ mv_obj_used } objects, { lv_includes } includes compared{ lv_limit }|.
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
    set_column_text( io_columns = lo_cols iv_column = 'LINES_LOC'  iv_text = |Lines { sy-sysid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'LINES_REM'  iv_text = |Lines { mv_remote_sid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'FIRST_DIFF' iv_text = '1st diff line' ).
    set_column_text( io_columns = lo_cols iv_column = 'UNAM_LOC'   iv_text = |Changed by { sy-sysid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'UDAT_LOC'   iv_text = |Changed on { sy-sysid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'UNAM_REM'   iv_text = |Changed by { mv_remote_sid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'UDAT_REM'   iv_text = |Changed on { mv_remote_sid }| ).
    set_column_text( io_columns = lo_cols iv_column = 'MESSAGE'    iv_text = 'Message' ).

    TRY.
        IF p_dry = abap_true.
          " Nothing remote to show in a dry run
          lo_cols->get_column( 'LINES_REM' )->set_visible( abap_false ).
          lo_cols->get_column( 'FIRST_DIFF' )->set_visible( abap_false ).
          lo_cols->get_column( 'UNAM_REM' )->set_visible( abap_false ).
          lo_cols->get_column( 'UDAT_REM' )->set_visible( abap_false ).
        ELSE.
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
    IF sy-subrc = 0 AND column = 'INCLUDE' AND p_dry = abap_false.
      show_diff( ls_r-include ).
    ENDIF.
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

ENDCLASS.

START-OF-SELECTION.
  NEW lcl_app( )->run( ).

*----------------------------------------------------------------------*
* Text elements (SE38 -> Goto -> Text Elements), max. 30 characters
*  Text symbols
*   B01  Selection
*   B02  Normalization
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
*----------------------------------------------------------------------*
