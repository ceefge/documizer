*&---------------------------------------------------------------------*
*& Report ZDZ_REMOTE_SRC_COMPARE
*&---------------------------------------------------------------------*
*& Massenvergleich von Quelltexten (aktive Version) zwischen dem lokalen
*& System (z.B. B4D) und einem Zielsystem (z.B. B4P) ueber eine
*& RFC-Destination aus SM59.
*&
*& Selektion: Pakete -> TADIR (PROG, CLAS, INTF, FUGR)
*&            -> Aufloesung bis auf Include-Ebene
*&            -> lokaler Quelltext (READ REPORT) vs. remote Quelltext
*&               (Versionsverwaltung, wie RSVRSRS3)
*& Ausgabe:   ALV mit Status je Include, Hotspot -> RSVRSRS3
*&
*& ANNAHMEN - am 14.12.2026 gegen RSVRSRS3 in S4H (Rel. 758) geprueft:
*&  (A1) Remote-Lesen: korrigiert auf SVRS_GET_VERSION_REPS_40 mit
*&       Importparameter DESTINATION (siehe Methode READ_REMOTE).
*&  (A2) Versionsnummer der aktiven Version '00000': bestaetigt.
*&  (A3) Parameternamen von RSVRSRS3: bestaetigt (Methode SHOW_DIFF).
*&
*& Nicht im Umfang (Version 1): Objekte, die nur im Zielsystem
*& existieren; DDIC; Dynpros; Textelemente; Customizing.
*&---------------------------------------------------------------------*
REPORT zdz_remote_src_compare.

TABLES tadir.
DATA gv_incl TYPE progname.

*----------------------------------------------------------------------*
* Selektionsbild
*----------------------------------------------------------------------*
SELECTION-SCREEN BEGIN OF BLOCK b1 WITH FRAME TITLE TEXT-b01.
  PARAMETERS     p_dest TYPE rfcdest OBLIGATORY.
  SELECT-OPTIONS s_devc FOR tadir-devclass OBLIGATORY.
  SELECT-OPTIONS s_type FOR tadir-object.
  SELECT-OPTIONS s_name FOR tadir-obj_name.
  SELECT-OPTIONS s_incl FOR gv_incl.
SELECTION-SCREEN END OF BLOCK b1.

SELECTION-SCREEN BEGIN OF BLOCK b2 WITH FRAME TITLE TEXT-b02.
  PARAMETERS p_trail AS CHECKBOX DEFAULT 'X'. " Leerzeichen am Zeilenende ignorieren
  PARAMETERS p_blank AS CHECKBOX DEFAULT 'X'. " Leerzeilen ignorieren
  PARAMETERS p_case  AS CHECKBOX DEFAULT ' '. " Gross/Klein ignorieren (auch in Literalen!)
  PARAMETERS p_comm  AS CHECKBOX DEFAULT ' '. " Kommentarzeilen ignorieren
  PARAMETERS p_equal AS CHECKBOX DEFAULT ' '. " Identische Includes anzeigen
SELECTION-SCREEN END OF BLOCK b2.

INITIALIZATION.
  s_type[] = VALUE #( sign = 'I' option = 'EQ'
                      ( low = 'PROG' ) ( low = 'CLAS' )
                      ( low = 'INTF' ) ( low = 'FUGR' ) ).
  " Nur Kunden-Includes vergleichen. Eigene Namensraeume (/XYZ/*) ergaenzen.
  s_incl[] = VALUE #( sign = 'I' option = 'CP'
                      ( low = 'Z*' )     ( low = 'Y*' )
                      ( low = 'LZ*' )    ( low = 'LY*' )
                      ( low = 'SAPLZ*' ) ( low = 'SAPLY*' ) ).

*----------------------------------------------------------------------*
* Anwendung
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
        lines_dev  TYPE i,
        lines_prd  TYPE i,
        first_diff TYPE i,
        unam_dev   TYPE trdir-unam,
        udat_dev   TYPE trdir-udat,
        unam_prd   TYPE trdir-unam,
        udat_prd   TYPE trdir-udat,
        message    TYPE char255,
      END OF ty_result,
      tt_result TYPE STANDARD TABLE OF ty_result WITH EMPTY KEY.

    CONSTANTS:
      c_equal   TYPE char20 VALUE 'GLEICH',
      c_diff    TYPE char20 VALUE 'ABWEICHEND',
      c_missing TYPE char20 VALUE 'FEHLT IM ZIEL',
      c_error   TYPE char20 VALUE 'FEHLER'.

    METHODS run.

  PRIVATE SECTION.
    TYPES tt_progname TYPE STANDARD TABLE OF progname WITH EMPTY KEY.

    DATA mt_result     TYPE tt_result.
    DATA mt_done       TYPE HASHED TABLE OF progname WITH UNIQUE KEY table_line.
    DATA mv_remote_sid TYPE syst_sysid.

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
    METHODS display.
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

    IF lt_tadir IS INITIAL.
      MESSAGE 'Keine Objekte zur Selektion gefunden' TYPE 'S' DISPLAY LIKE 'W'.
      RETURN.
    ENDIF.

    LOOP AT lt_tadir INTO DATA(ls_tadir).
      cl_progress_indicator=>progress_indicate(
        i_text               = |{ ls_tadir-object } { ls_tadir-obj_name }|
        i_processed          = sy-tabix
        i_total              = lines( lt_tadir )
        i_output_immediately = abap_false ).

      LOOP AT get_includes( ls_tadir ) INTO DATA(lv_include).
        " Gemeinsam genutzte Includes nur einmal vergleichen
        INSERT lv_include INTO TABLE mt_done.
        IF sy-subrc = 0.
          compare_include( is_tadir = ls_tadir iv_include = lv_include ).
        ENDIF.
      ENDLOOP.
    ENDLOOP.

    IF p_equal = abap_false.
      DELETE mt_result WHERE status = c_equal.
    ENDIF.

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
      MESSAGE |Destination { p_dest } nicht erreichbar: { lv_msg }| TYPE 'S' DISPLAY LIKE 'E'.
      rv_ok = abap_false.
      RETURN.
    ENDIF.

    mv_remote_sid = ls_info-rfcsysid.
    IF mv_remote_sid = sy-sysid.
      MESSAGE |Destination { p_dest } zeigt auf das eigene System { sy-sysid }| TYPE 'S' DISPLAY LIKE 'E'.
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
        " Klassenpool + alle Sektions-, Methoden- und lokalen Includes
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
          FIND REGEX `^(/[^/]+/)(.+)$` IN is_tadir-obj_name SUBMATCHES lv_ns lv_rest.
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

    SORT rt_includes.
    DELETE ADJACENT DUPLICATES FROM rt_includes.
    IF s_incl[] IS NOT INITIAL.
      DELETE rt_includes WHERE table_line NOT IN s_incl.
    ENDIF.
  ENDMETHOD.

  METHOD compare_include.
    DATA lt_local TYPE string_table.

    " Nur Includes, die lokal aktiv existieren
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
    <r>-unam_dev = ls_trdir_local-unam.
    <r>-udat_dev = ls_trdir_local-udat.

    READ REPORT iv_include INTO lt_local STATE 'A'.
    IF sy-subrc <> 0.
      <r>-icon    = icon_message_error.
      <r>-status  = c_error.
      <r>-message = 'Lokaler Quelltext nicht lesbar'.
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

    <r>-unam_prd = ls_trdir_remote-unam.
    <r>-udat_prd = ls_trdir_remote-udat.

    normalize( CHANGING ct_source = lt_local ).
    normalize( CHANGING ct_source = lt_remote ).
    <r>-lines_dev = lines( lt_local ).
    <r>-lines_prd = lines( lt_remote ).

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
    " (A1) VERIFIZIERT in S4H (Release 758), 14.12.2026:
    "      RSVRSRS3 -> Include RSVCRSST, FORM GET_VERSIONS ruft
    "      SVRS_GET_REPS_FROM_OBJECT *lokal* auf und uebergibt die
    "      Destination als Importparameter DESTINATION (kein
    "      CALL FUNCTION ... DESTINATION in RSVRSRS3). Fuer OBJECT_TYPE
    "      'REPS' delegiert dieser Baustein an SVRS_GET_VERSION_REPS_40,
    "      der intern per CALL FUNCTION ... DESTINATION remote liest.
    "      Wir rufen SVRS_GET_VERSION_REPS_40 direkt auf: gleicher Weg,
    "      aber die Ausnahmen SYSTEM_FAILURE / COMMUNICATION_FAILURE
    "      bleiben getrennt. Der Wrapper wuerde sie auf NO_VERSION
    "      abbilden, ein Verbindungsfehler saehe dann aus wie "fehlt im Ziel".
    " (A2) VERIFIZIERT: Include RSVCVDCT, NULL_VERSNO = '00000';
    "      SVRS_GET_VERSION_LOCAL liest bei NULL_VERSNO/ACTI_VERSNO die
    "      aktive Fassung aus dem Repository. '99999' (MODI_VERSNO) waere
    "      die inaktive Fassung.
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
    IF ev_subrc > 1 AND sy-msgid IS NOT INITIAL.
      MESSAGE ID sy-msgid TYPE 'S' NUMBER sy-msgno
              WITH sy-msgv1 sy-msgv2 sy-msgv3 sy-msgv4 INTO ev_message.
    ELSEIF ev_subrc > 1.
      ev_message = |RFC-Fehler { ev_subrc } beim Lesen von { iv_include }|.
    ENDIF.

    IF ev_subrc = 0 AND lt_repos IS INITIAL AND lt_trdir IS INITIAL.
      ev_subrc = 1. " leer zurueck = im Ziel nicht vorhanden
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
        <l> = replace( val = <l> regex = `\s+$` with = `` ).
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
        rv_idx = sy-index. " Zeile im normalisierten Text
        RETURN.
      ENDIF.
    ENDDO.
  ENDMETHOD.

  METHOD display.
    TRY.
        cl_salv_table=>factory( IMPORTING r_salv_table = DATA(lo_alv)
                                CHANGING  t_table      = mt_result ).
      CATCH cx_salv_msg INTO DATA(lx).
        MESSAGE lx TYPE 'E'.
    ENDTRY.

    lo_alv->get_functions( )->set_all( abap_true ).
    lo_alv->get_columns( )->set_optimize( abap_true ).
    lo_alv->get_display_settings( )->set_list_header(
      |Quelltextvergleich { sy-sysid } <-> { mv_remote_sid } ({ p_dest })| ).

    TRY.
        DATA(lo_cols) = lo_alv->get_columns( ).
        CAST cl_salv_column_table( lo_cols->get_column( 'INCLUDE' )
          )->set_cell_type( if_salv_c_cell_type=>hotspot ).
        lo_cols->get_column( 'ICON' )->set_short_text( 'Status' ).
        lo_cols->get_column( 'LINES_DEV' )->set_medium_text( |Zeilen { sy-sysid }| ).
        lo_cols->get_column( 'LINES_PRD' )->set_medium_text( |Zeilen { mv_remote_sid }| ).
        lo_cols->get_column( 'UNAM_DEV' )->set_medium_text( |Geändert von { sy-sysid }| ).
        lo_cols->get_column( 'UDAT_DEV' )->set_medium_text( |Geändert am { sy-sysid }| ).
        lo_cols->get_column( 'UNAM_PRD' )->set_medium_text( |Geändert von { mv_remote_sid }| ).
        lo_cols->get_column( 'UDAT_PRD' )->set_medium_text( |Geändert am { mv_remote_sid }| ).
        lo_cols->get_column( 'FIRST_DIFF' )->set_medium_text( '1. Abweichung Zeile' ).
      CATCH cx_salv_not_found.
    ENDTRY.

    SET HANDLER on_link_click FOR lo_alv->get_event( ).
    lo_alv->display( ).
  ENDMETHOD.

  METHOD on_link_click.
    READ TABLE mt_result INTO DATA(ls_r) INDEX row.
    IF sy-subrc = 0 AND column = 'INCLUDE'.
      show_diff( ls_r-include ).
    ENDIF.
  ENDMETHOD.

  METHOD show_diff.
    " (A3) VERIFIZIERT in RSVRSRS3 (PARAMETERS-Block am Programmanfang):
    "      OBJNAME, OBJNAM2, OBJTYP1, OBJTYP2, VERSNO1, VERSNO2,
    "      INFOLN1A/B, INFOLN2A/B, LOG_DST1, LOG_DEST, REM_SYS1, REM_SYST.
    "      Nur LOG_DST1 gesetzt -> REMOTE_COMP = TRUE, SORT_VERS = FALSE:
    "      links = Seite 2 (lokal), rechts = Seite 1 (LOG_DST1 = Ziel).
    "      REM_SYS1 dient nur der Anzeige (REMSYST_RGT).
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
* Textelemente (SE38 -> Springen -> Textelemente)
*  TEXT-B01  Selektion
*  TEXT-B02  Normalisierung
* Selektionstexte
*  P_DEST  RFC-Destination Zielsystem
*  S_DEVC  Paket
*  S_TYPE  Objekttyp
*  S_NAME  Objektname
*  S_INCL  Include-Filter (Kundennamensraum)
*  P_TRAIL Leerzeichen am Zeilenende ignorieren
*  P_BLANK Leerzeilen ignorieren
*  P_CASE  Gross-/Kleinschreibung ignorieren
*  P_COMM  Kommentarzeilen ignorieren
*  P_EQUAL Identische Includes anzeigen
*----------------------------------------------------------------------*
