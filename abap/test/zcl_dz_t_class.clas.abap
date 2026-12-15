"! Test fixture for ZDZ_REMOTE_SRC_COMPARE - do not change
CLASS zcl_dz_t_class DEFINITION
  PUBLIC
  FINAL
  CREATE PUBLIC .

  PUBLIC SECTION.
    INTERFACES zif_dz_t_intf.
    METHODS alpha RETURNING VALUE(rv_value) TYPE i.
    METHODS beta  RETURNING VALUE(rv_value) TYPE i.
    METHODS gamma RETURNING VALUE(rv_value) TYPE string.
  PROTECTED SECTION.
  PRIVATE SECTION.
ENDCLASS.



CLASS zcl_dz_t_class IMPLEMENTATION.

  METHOD alpha.
    rv_value = 1.
  ENDMETHOD.

  METHOD beta.
    rv_value = alpha( ) + 1.
  ENDMETHOD.

  METHOD gamma.
    rv_value = |alpha { alpha( ) } beta { beta( ) }|.
  ENDMETHOD.

  METHOD zif_dz_t_intf~run.
    rv_text = gamma( ).
  ENDMETHOD.

ENDCLASS.
